"""upload.sh 的测试：对着本地的假 S3（fake_s3.py）真跑脚本，不碰任何真实存储。

- SigV4VerifierTests：单元测试，先用 AWS 文档的官方示例确认假 S3 的验签器本身是对的
- UploadBehavior：集成测试（Given / When / Then），覆盖上传、重试、失败判定与密钥不进 argv

脚本固定用 /bin/bash 跑（macOS 上是 3.2，与 runner 一致），并分别在 C 和 UTF-8 locale 下跑：
bash 3.2 在 UTF-8 下会把紧跟变量名的全角字符并进变量名，C locale 下看不出来。

运行：python3 -m unittest discover -s s3-upload -v
"""

import hashlib
import os
import re
import shutil
import socket
import subprocess
import tempfile
import unittest
from pathlib import Path

from fake_s3 import FakeS3, sigv4_signature

SCRIPT = Path(__file__).with_name("upload.sh")
ACCESS_KEY_ID = "TESTACCESSKEYID"
# 含 \ 和 "：curl 配置文件里引号内的这两个字符是转义符，没处理会把密钥读错
SECRET_ACCESS_KEY = 'test/secret+key=with\\back"quote'
BUCKET = "screenshots"
UUID_PATTERN = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

# 截图 CI 实际会遇到的文件名：中文、全角逗号、空格、+、子目录
FIXTURE_FILES = {
  "Screen_DAMA_26.12.5_0_light.png": b"\x89PNG light",
  "Screen_DAMA_26.12.5，英文_1_dark.png": b"\x89PNG dark english",
  "nested/with space+plus.png": b"\x89PNG nested",
  # curl 默认对 --upload-file 的路径做 glob 展开（[1-2]、{x,y}），#Preview 的 displayName 里出现括号并不稀奇
  "glob[1-2]{x,y}.png": b"\x89PNG glob",
  "meta.json": b'{"files": 3}\n',
  "notes": b"no extension",
}


def write_fixture(directory, files):
  for relative_path, content in files.items():
    path = Path(directory, relative_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content)


def closed_port():
  """拿一个当前没人监听的端口。"""
  with socket.socket() as probe:
    probe.bind(("127.0.0.1", 0))
    return probe.getsockname()[1]


class UploadRun:
  """跑一次 upload.sh 的结果：退出码、输出，以及写进 GITHUB_OUTPUT 的内容。"""

  def __init__(self, completed, outputs):
    self.returncode = completed.returncode
    self.stdout = completed.stdout
    self.stderr = completed.stderr
    self.outputs = outputs

  def describe(self):
    return f"exit {self.returncode}\nstdout:\n{self.stdout}\nstderr:\n{self.stderr}"


def run_upload(source_dir, endpoint, *, prefix="", region="", locale="C", extra_path=None):
  with tempfile.TemporaryDirectory() as scratch:
    github_output = Path(scratch, "github_output")
    github_output.touch()
    path = "/usr/bin:/bin" if extra_path is None else f"{extra_path}:/usr/bin:/bin"
    env = {
      "PATH": path,
      "HOME": scratch,
      "LC_ALL": locale,
      "LANG": locale,
      "GITHUB_OUTPUT": str(github_output),
      "SOURCE_DIR": str(source_dir),
      "S3_BUCKET": BUCKET,
      "S3_ENDPOINT": endpoint,
      "S3_ACCESS_KEY_ID": ACCESS_KEY_ID,
      "S3_SECRET_ACCESS_KEY": SECRET_ACCESS_KEY,
      "S3_REGION": region,
      "OBJECT_PREFIX": prefix,
    }
    completed = subprocess.run(
      ["/bin/bash", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=120,
    )
    outputs = dict(
      line.split("=", 1) for line in github_output.read_text().splitlines() if "=" in line
    )
  return UploadRun(completed, outputs)


class SigV4VerifierTests(unittest.TestCase):
  def test_matches_aws_documentation_example(self):
    # AWS 文档「Signature Calculations for the Authorization Header」的 PUT Object 示例
    headers = {
      "date": "Fri, 24 May 2013 00:00:00 GMT",
      "host": "examplebucket.s3.amazonaws.com",
      "x-amz-content-sha256": "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072",
      "x-amz-date": "20130524T000000Z",
      "x-amz-storage-class": "REDUCED_REDUNDANCY",
    }
    self.assertEqual(
      hashlib.sha256(b"Welcome to Amazon S3.").hexdigest(), headers["x-amz-content-sha256"],
      "baseline: the example's payload hash must match its body",
    )
    signature = sigv4_signature(
      "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "PUT", "/test%24file.text", headers,
      sorted(headers), "20130524T000000Z", "20130524/us-east-1/s3/aws4_request",
    )
    self.assertEqual(
      signature, "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd",
      "fake S3 verifier disagrees with the AWS documentation example",
    )


class UploadBehavior(unittest.TestCase):
  def setUp(self):
    self.source_dir = Path(tempfile.mkdtemp())
    self.addCleanup(shutil.rmtree, self.source_dir)

  def test_given_nested_unicode_files_when_uploading_then_every_file_lands_under_one_prefix(self):
    write_fixture(self.source_dir, FIXTURE_FILES)
    expected = sorted([
      ("Screen_DAMA_26.12.5_0_light.png", "image/png", FIXTURE_FILES["Screen_DAMA_26.12.5_0_light.png"]),
      ("Screen_DAMA_26.12.5，英文_1_dark.png", "image/png", FIXTURE_FILES["Screen_DAMA_26.12.5，英文_1_dark.png"]),
      ("glob[1-2]{x,y}.png", "image/png", FIXTURE_FILES["glob[1-2]{x,y}.png"]),
      ("meta.json", "application/json", FIXTURE_FILES["meta.json"]),
      ("nested/with space+plus.png", "image/png", FIXTURE_FILES["nested/with space+plus.png"]),
      ("notes", "application/octet-stream", FIXTURE_FILES["notes"]),
    ])

    for locale in ("C", "en_US.UTF-8"):
      with self.subTest(locale=locale), FakeS3(ACCESS_KEY_ID, SECRET_ACCESS_KEY) as s3:
        run = run_upload(self.source_dir, s3.endpoint, locale=locale)

        self.assertEqual(run.returncode, 0, f"upload should succeed\n{run.describe()}")
        self.assertEqual(s3.rejected, [], "no request should fail signature or payload-hash checks")
        prefix = run.outputs.get("prefix", "")
        self.assertRegex(prefix, UUID_PATTERN, "an empty prefix input should yield a random UUID")
        uploaded = sorted(
          (stored.key.removeprefix(f"{prefix}/"), stored.content_type, stored.body) for stored in s3.objects
        )
        self.assertEqual(uploaded, expected, "uploaded objects should mirror the source directory under the prefix")
        self.assertEqual({stored.bucket for stored in s3.objects}, {BUCKET}, "every object should go to the bucket")
        self.assertTrue(
          all(stored.key.startswith(f"{prefix}/") for stored in s3.objects), "every key should start with the prefix",
        )
        self.assertTrue(
          all(stored.scope.endswith("/auto/s3/aws4_request") for stored in s3.objects),
          "an empty region input should sign for region auto",
        )
        self.assertTrue(
          all({"content-type", "x-amz-content-sha256"} <= set(stored.signed_headers) for stored in s3.objects),
          "content type and payload hash should be covered by the signature",
        )

  def test_given_explicit_prefix_and_region_when_uploading_then_keys_and_scope_use_them(self):
    write_fixture(self.source_dir, {"a.png": b"a"})

    with FakeS3(ACCESS_KEY_ID, SECRET_ACCESS_KEY) as s3:
      run = run_upload(self.source_dir, f"{s3.endpoint}/", prefix="/pr-380/ios18/", region="eu-central-1")

    self.assertEqual(run.returncode, 0, f"upload should succeed\n{run.describe()}")
    self.assertEqual(run.outputs.get("prefix"), "pr-380/ios18", "slashes around the prefix should be trimmed")
    self.assertEqual([stored.key for stored in s3.objects], ["pr-380/ios18/a.png"], "key should be prefix/path")
    self.assertTrue(s3.objects[0].scope.endswith("/eu-central-1/s3/aws4_request"), "should sign for the given region")

  def test_given_server_fails_once_when_uploading_then_retries_and_succeeds(self):
    write_fixture(self.source_dir, {"flaky.png": b"flaky"})

    with FakeS3(ACCESS_KEY_ID, SECRET_ACCESS_KEY) as s3:
      s3.respond_with = lambda key, attempt: 500 if attempt == 1 else None
      run = run_upload(self.source_dir, s3.endpoint)

    self.assertEqual(run.returncode, 0, f"a single 500 should be retried\n{run.describe()}")
    self.assertEqual(list(s3.attempts.values()), [2], "should take exactly one retry")
    self.assertEqual(len(s3.objects), 1, "the object should be stored after the retry")

  def test_given_server_keeps_failing_when_uploading_then_exits_with_error_and_no_output(self):
    write_fixture(self.source_dir, {"broken.png": b"broken"})

    with FakeS3(ACCESS_KEY_ID, SECRET_ACCESS_KEY) as s3:
      s3.respond_with = lambda key, attempt: 500
      run = run_upload(self.source_dir, s3.endpoint)

    self.assertNotEqual(run.returncode, 0, "persistent 500 must fail the step")
    self.assertEqual(list(s3.attempts.values()), [3], "should give up after 3 attempts")
    self.assertIn("::error::", run.stdout, "failure should be reported as a GitHub error annotation")
    self.assertNotIn("prefix", run.outputs, "a failed upload must not publish a prefix")

  def test_given_endpoint_refuses_connection_when_uploading_then_exits_with_error(self):
    # 回归：macOS 自带 curl 8.14 带 --retry 时连接被拒也返回 0，脚本必须靠状态码判出失败
    write_fixture(self.source_dir, {"a.png": b"a"})

    run = run_upload(self.source_dir, f"http://127.0.0.1:{closed_port()}")

    self.assertNotEqual(run.returncode, 0, f"connection refused must fail the step\n{run.describe()}")
    self.assertIn("HTTP 000", run.stdout, "a connection failure should show up as HTTP 000")
    self.assertNotIn("prefix", run.outputs, "a failed upload must not publish a prefix")

  def test_given_credentials_when_uploading_then_they_never_appear_in_curl_arguments(self):
    write_fixture(self.source_dir, {"a.png": b"a"})
    shim_dir = Path(tempfile.mkdtemp())
    self.addCleanup(shutil.rmtree, shim_dir)
    arguments_log = shim_dir / "curl-arguments.log"
    # 套一层假 curl：记下参数再交给真 curl
    shim = shim_dir / "curl"
    shim.write_text(f'#!/bin/bash\nprintf "%s\\n" "$@" >> "{arguments_log}"\nexec /usr/bin/curl "$@"\n')
    shim.chmod(0o755)

    with FakeS3(ACCESS_KEY_ID, SECRET_ACCESS_KEY) as s3:
      run = run_upload(self.source_dir, s3.endpoint, extra_path=shim_dir)

    self.assertEqual(run.returncode, 0, f"upload through the shim should succeed\n{run.describe()}")
    arguments = arguments_log.read_text()
    self.assertIn("--aws-sigv4", arguments, "baseline: the shim should have seen the real curl invocation")
    self.assertNotIn(SECRET_ACCESS_KEY, arguments, "the secret key must not be passed on the command line")
    self.assertNotIn(ACCESS_KEY_ID, arguments, "the access key id must not be passed on the command line")

  def test_given_empty_directory_when_uploading_then_succeeds_with_warning(self):
    with FakeS3(ACCESS_KEY_ID, SECRET_ACCESS_KEY) as s3:
      run = run_upload(self.source_dir, s3.endpoint)

    self.assertEqual(run.returncode, 0, f"an empty directory is not an error\n{run.describe()}")
    self.assertIn("::warning::", run.stdout, "an empty directory should be flagged as a warning")
    self.assertEqual(s3.objects, [], "nothing should be uploaded")

  def test_given_missing_source_dir_when_uploading_then_exits_with_error(self):
    missing = self.source_dir / "does-not-exist"

    run = run_upload(missing, "http://127.0.0.1:9")

    self.assertNotEqual(run.returncode, 0, "a missing source directory must fail the step")
    self.assertIn("::error::", run.stdout, "should explain that source-dir is not a directory")


if __name__ == "__main__":
  unittest.main()
