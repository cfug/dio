# For http2_adapter pinning tests
HTTPBUN_HOST="${HTTPBUN_HOST:-httpbun.com}"
openssl s_client \
  -servername "$HTTPBUN_HOST" \
  -connect "$HTTPBUN_HOST:443" < /dev/null 2>/dev/null \
  | openssl x509 -noout -fingerprint -sha256 > plugins/http2_adapter/test/_pinning_http2.txt 2>/dev/null
