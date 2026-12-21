#!/bin/bash
# 把一个目录里的文件逐个 PUT 到 S3 兼容存储（Cloudflare R2、AWS S3），对象 key 为「前缀/相对路径」。
#
# 只用系统自带的 curl（--aws-sigv4 签名）、jq 和 shasum，不引入任何第三方代码碰密钥。
# 兼容 macOS 的 /bin/bash 3.2。
#
# 环境变量：
#   SOURCE_DIR            必填，要上传的目录
#   S3_BUCKET             必填
#   S3_ENDPOINT           必填，如 https://<account-id>.r2.cloudflarestorage.com
#   S3_ACCESS_KEY_ID      必填
#   S3_SECRET_ACCESS_KEY  必填
#   S3_REGION             选填，默认 auto（R2 的写法；AWS S3 填真实区域）
#   OBJECT_PREFIX         选填，对象 key 的前缀；留空则生成一个随机 UUID
#   GITHUB_OUTPUT         有的话把实际用的前缀写成 prefix 输出
set -euo pipefail

: "${SOURCE_DIR:?缺少 SOURCE_DIR}"
: "${S3_BUCKET:?缺少 S3_BUCKET}"
: "${S3_ENDPOINT:?缺少 S3_ENDPOINT}"
: "${S3_ACCESS_KEY_ID:?缺少 S3_ACCESS_KEY_ID}"
: "${S3_SECRET_ACCESS_KEY:?缺少 S3_SECRET_ACCESS_KEY}"

readonly max_attempts=3
region="${S3_REGION:-auto}"
endpoint="${S3_ENDPOINT%/}"
source_dir="${SOURCE_DIR%/}"
prefix="${OBJECT_PREFIX:-}"
# 前缀两端的 / 去掉，避免 key 里出现空段
while [ "${prefix#/}" != "$prefix" ]; do prefix="${prefix#/}"; done
while [ "${prefix%/}" != "$prefix" ]; do prefix="${prefix%/}"; done
if [ -z "$prefix" ]; then
  prefix="$(uuidgen | tr '[:upper:]' '[:lower:]')"
fi

if [ ! -d "$source_dir" ]; then
  echo "::error::source-dir 不是目录：${source_dir}"
  exit 1
fi

# 对象 key 逐段做 URI 编码（保留 /）。文件名里常有中文、全角标点、空格和 +，
# 不编码的话 + 会被当成空格，签名里的路径也会和服务端算的对不上
encode_key() {
  jq -rn --arg key "$1" '$key | split("/") | map(@uri) | join("/")'
}

content_type() {
  case "$1" in
    *.png) echo "image/png" ;;
    *.jpg | *.jpeg) echo "image/jpeg" ;;
    *.gif) echo "image/gif" ;;
    *.svg) echo "image/svg+xml" ;;
    *.json) echo "application/json" ;;
    *.html) echo "text/html; charset=utf-8" ;;
    *.txt | *.log) echo "text/plain; charset=utf-8" ;;
    *.xml) echo "application/xml" ;;
    *) echo "application/octet-stream" ;;
  esac
}

# curl 配置文件里双引号内的 \ 和 " 是转义符：密钥里有的话不先转义就会被读错，签名对不上
config_escape() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '%s' "$value"
}
curl_user="$(config_escape "${S3_ACCESS_KEY_ID}:${S3_SECRET_ACCESS_KEY}")"

response_body="$(mktemp)"
trap 'rm -f "$response_body"' EXIT

# PUT 一个文件，打印 HTTP 状态码（连不上时为 000）。
#
# 成败只看状态码，不看 curl 的退出码：macOS 自带的 curl 8.14 带上 --retry 时，
# 连接被拒（exit 7）也会返回 0。所以这里不用 --retry，重试由调用方自己做。
#
# - 密钥经 -K - 从 stdin 交给 curl，不进 argv（同一台 self-hosted runner 上 ps 看得到别的进程的参数）
# - --globoff：curl 默认把 --upload-file 的路径当 glob 展开，文件名里的 [1-2]、{a,b} 会让它找不到文件
# - x-amz-content-sha256 填文件的真实哈希而不是 UNSIGNED-PAYLOAD：存储端会校验，传坏了直接拒收
put_object() {
  local file="$1" url="$2" payload_hash
  payload_hash="$(shasum -a 256 "$file" | cut -d ' ' -f 1)"
  printf 'user = "%s"\n' "$curl_user" |
    curl --silent --show-error --globoff \
      --aws-sigv4 "aws:amz:${region}:s3" \
      -K - \
      -H "Content-Type: $(content_type "$file")" \
      -H "x-amz-content-sha256: ${payload_hash}" \
      --upload-file "$file" \
      --output "$response_body" \
      --write-out '%{http_code}' \
      "$url" || true
}

uploaded=0
while IFS= read -r -d '' file; do
  key="${prefix}/${file#"${source_dir}"/}"
  url="${endpoint}/${S3_BUCKET}/$(encode_key "$key")"
  attempt=1
  while :; do
    status="$(put_object "$file" "$url")"
    case "$status" in
      2??) break ;;
    esac
    if [ "$attempt" -ge "$max_attempts" ]; then
      echo "::error::上传 ${key} 失败：HTTP ${status}，已试 ${attempt} 次"
      cat "$response_body"
      exit 1
    fi
    echo "上传 ${key} 得到 HTTP ${status}（第 ${attempt} 次），${attempt} 秒后重试"
    sleep "$attempt"
    attempt=$((attempt + 1))
  done
  echo "uploaded ${key}"
  uploaded=$((uploaded + 1))
done < <(find "$source_dir" -type f -print0 | sort -z)

if [ "$uploaded" -eq 0 ]; then
  echo "::warning::${source_dir} 里没有文件，什么都没上传"
fi
echo "${uploaded} file(s) uploaded under ${prefix}/"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "prefix=${prefix}" >> "$GITHUB_OUTPUT"
fi
