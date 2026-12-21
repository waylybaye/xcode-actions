"""测试用的假 S3：只认 PUT Object，按 SigV4 规范独立验签，记下收到的每个对象。

验签不依赖 botocore，只用标准库，CI 上不用装任何东西；它本身由 test_upload.py 用
AWS 文档的官方示例校验过。
"""

import hashlib
import hmac
import threading
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote


def _hmac(key, message):
  return hmac.new(key, message.encode("utf-8"), hashlib.sha256).digest()


def sigv4_signature(secret_key, method, raw_path, headers, signed_headers, amz_date, scope):
  """按 S3 的 SigV4 规则算签名。

  - raw_path：请求行里的原始路径（已经 URI 编码过）。S3 的 canonical URI 就是它本身，不再二次编码
  - headers：小写头名 → 值
  - scope：`<日期>/<区域>/<服务>/aws4_request`
  """
  canonical_headers = "".join(f"{name}:{' '.join(headers[name].split())}\n" for name in signed_headers)
  canonical_request = "\n".join([
    method,
    raw_path,
    "",  # PUT Object 没有查询串
    canonical_headers,
    ";".join(signed_headers),
    headers["x-amz-content-sha256"],
  ])
  string_to_sign = "\n".join([
    "AWS4-HMAC-SHA256",
    amz_date,
    scope,
    hashlib.sha256(canonical_request.encode("utf-8")).hexdigest(),
  ])
  date, region, service, terminator = scope.split("/")
  signing_key = _hmac(_hmac(_hmac(_hmac(f"AWS4{secret_key}".encode("utf-8"), date), region), service), terminator)
  return hmac.new(signing_key, string_to_sign.encode("utf-8"), hashlib.sha256).hexdigest()


def parse_authorization(value):
  """把 `AWS4-HMAC-SHA256 Credential=…, SignedHeaders=…, Signature=…` 拆成字典。"""
  algorithm, rest = value.split(" ", 1)
  fields = dict(part.strip().split("=", 1) for part in rest.split(","))
  access_key_id, scope = fields["Credential"].split("/", 1)
  return {
    "algorithm": algorithm,
    "access_key_id": access_key_id,
    "scope": scope,
    "signed_headers": fields["SignedHeaders"].split(";"),
    "signature": fields["Signature"],
  }


@dataclass
class StoredObject:
  """假 S3 收到的一次 PUT。"""
  bucket: str
  key: str
  body: bytes
  content_type: str
  scope: str
  signed_headers: list
  signature_valid: bool
  payload_hash_valid: bool


class FakeS3:
  """在 127.0.0.1 的随机端口上起一个假 S3。

  - `objects`：签名通过、返回 200 的对象
  - `rejected`：签名或内容哈希不对、返回 403 的请求（排查签名问题时看它）
  - `respond_with`：按 key 决定状态码，用来模拟服务端出错；返回 None 表示正常处理
  """

  def __init__(self, access_key_id, secret_key):
    self.access_key_id = access_key_id
    self.secret_key = secret_key
    self.objects = []
    self.rejected = []
    self.attempts = {}
    self.respond_with = lambda key, attempt: None
    fake = self

    class Handler(BaseHTTPRequestHandler):
      def do_PUT(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        bucket, raw_key = self.path.lstrip("/").split("/", 1)
        key = unquote(raw_key)
        fake.attempts[key] = fake.attempts.get(key, 0) + 1

        forced_status = fake.respond_with(key, fake.attempts[key])
        if forced_status is not None:
          return self._reply(forced_status)

        headers = {name.lower(): value for name, value in self.headers.items()}
        authorization = parse_authorization(headers["authorization"])
        expected = sigv4_signature(
          fake.secret_key, "PUT", self.path, headers,
          authorization["signed_headers"], headers["x-amz-date"], authorization["scope"],
        )
        signature_valid = (
          authorization["access_key_id"] == fake.access_key_id
          and hmac.compare_digest(expected, authorization["signature"])
        )
        stored = StoredObject(
          bucket=bucket,
          key=key,
          body=body,
          content_type=headers.get("content-type", ""),
          scope=authorization["scope"],
          signed_headers=authorization["signed_headers"],
          signature_valid=signature_valid,
          payload_hash_valid=headers.get("x-amz-content-sha256") == hashlib.sha256(body).hexdigest(),
        )
        if not (stored.signature_valid and stored.payload_hash_valid):
          fake.rejected.append(stored)
          return self._reply(403)
        fake.objects.append(stored)
        self._reply(200)

      def _reply(self, status):
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()

      def log_message(self, *args):
        pass

    self._server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    self.endpoint = f"http://127.0.0.1:{self._server.server_address[1]}"
    self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)

  def __enter__(self):
    self._thread.start()
    return self

  def __exit__(self, *exc):
    self._server.shutdown()
    self._server.server_close()


def serve(state_dir, access_key_id, secret_key):
  """CI 冒烟测试用：起一个假 S3 一直跑，直到进程被杀。

  - `<state_dir>/endpoint`：启动好以后写入的地址，调用方轮询它判断服务已就绪
  - `<state_dir>/objects`：每存下一个对象追加一行 `<bucket>/<key>`
  """
  import pathlib
  import time

  state = pathlib.Path(state_dir)
  state.mkdir(parents=True, exist_ok=True)
  objects_file = state / "objects"
  objects_file.touch()
  with FakeS3(access_key_id, secret_key) as s3:
    (state / "endpoint").write_text(s3.endpoint)
    recorded = 0
    while True:
      while recorded < len(s3.objects):
        stored = s3.objects[recorded]
        with objects_file.open("a", encoding="utf-8") as output:
          output.write(f"{stored.bucket}/{stored.key}\n")
        recorded += 1
      time.sleep(0.1)


if __name__ == "__main__":
  import sys

  if len(sys.argv) != 5 or sys.argv[1] != "serve":
    sys.exit("usage: fake_s3.py serve <state-dir> <access-key-id> <secret-key>")
  serve(*sys.argv[2:])
