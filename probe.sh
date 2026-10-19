#!/usr/bin/env bash
# Per-server jwt_validation probe: raw JSON-RPC over Streamable HTTP through the gateway.
# One fresh MCP session per case: initialize, notifications/initialized, tools/call (default whoami {}).
#
# Usage: GW=https://<gateway>/m/<workspace-slug> SERVER=<server slug> TOKEN_URL=<IdP token endpoint> \
#        CLIENT_A=<id> SECRET_A=<secret> CLIENT_B=<id> SECRET_B=<secret> [KEY=<gateway service key>] \
#        [HDR=authorization] [TOOL=whoami] [ARGS='{}'] [METHOD=tools/list] [EXTRA='<header>'] [PRE_SLEEP=<s>] \
#        [OUT=<dir>] bash probe.sh [case ...]
# Tokens are minted by client credentials (A and B = two clients with different azp). HDR = the server's
# jwt_validation headerKey. KEY is needed for the cases that don't use the JWT as the gateway credential.
# The probe writes no tokens itself (OUT/tokens.txt holds decoded claims only), but OUT/*.body holds whatever the
# upstream echoes: with bearer forwarding or a signed jwt_header that includes a live token. Keep OUT private.
set -euo pipefail

GW=${GW:?MCP base URL, see usage}; SERVER=${SERVER:?server slug}; TOKEN_URL=${TOKEN_URL:?}
HDR=${HDR:-authorization}; KEY=${KEY:-none}
RUN=${RUN:-jwt-$(date -u +%H%M%S)}; OUT=${OUT:-/tmp/mcp-jwt-out}
umask 077; mkdir -p "$OUT"

mint() { # <client id> <secret> -> access token
  curl -s "$TOKEN_URL" -d grant_type=client_credentials --data-urlencode "client_id=$1" \
    --data-urlencode "client_secret=$2" ${SCOPE:+--data-urlencode "scope=$SCOPE"} | jq -r .access_token
}
A=$(mint "${CLIENT_A:?}" "${SECRET_A:?}"); B=$(mint "${CLIENT_B:?}" "${SECRET_B:?}")
[[ "$A" == ey* && "$B" == ey* ]] || { echo "could not mint tokens" >&2; exit 1; }
# flip one character in the signature
sig=${A##*.}; c=${sig:5:1}; [[ $c == A ]] && n=B || n=A; BADSIG="${A%.*}.${sig:0:5}${n}${sig:6}"
claims() { cut -d. -f2 <<<"$1" | tr '_-' '/+' | base64 -d 2>/dev/null | jq -c '{iss,azp,sub,aud,groups,iat,exp}' 2>/dev/null || true; }
{ echo "token A claims: $(claims "$A")"; echo "token B claims: $(claims "$B")"; } > "$OUT/tokens.txt"
sleep "${PRE_SLEEP:-0}"   # age the tokens (maxTokenAge cases)

# case -> headers beyond the service key
case_hdrs() {
  case "$1" in
    nojwt) ;;
    garbage) echo "$HDR: Bearer not-a-jwt" ;;
    badsig) echo "$HDR: Bearer $BADSIG" ;;
    valid) echo "$HDR: Bearer $A" ;;
    valid-nobearer) echo "$HDR: $A" ;;
    other-client) echo "$HDR: Bearer $B" ;;
    valid-in-authz) echo "authorization: Bearer $A" ;;   # for HDR != authorization: token in the wrong header
    # no service key: the IdP JWT is the gateway credential
    jwtkey-only) echo "x-portkey-api-key: $A" ;;
    jwtkey-authz) printf '%s\n' "x-portkey-api-key: $A" "authorization: Bearer $A" ;;
    jwtkey-mixed) printf '%s\n' "x-portkey-api-key: $B" "authorization: Bearer $A" ;;   # gateway auth as B, jwt_validation sees A
    jwtkey-bad) echo "x-portkey-api-key: $BADSIG" ;;
    *) echo "unknown case $1" >&2; exit 1 ;;
  esac
}
ALL=(nojwt garbage badsig valid valid-nobearer other-client)
want=("$@"); [[ ${#want[@]} -gt 0 ]] || want=("${ALL[@]}")

post() { # <case> <step> <session> <body>; uses hdrs[]
  local c=$1 s=$2 sid=$3 body=$4
  local args=(-s -o "$OUT/$c-$s.body" -D "$OUT/$c-$s.headers" -w '%{http_code}' -X POST "$GW/$SERVER/mcp"
    -H 'content-type: application/json' -H 'accept: application/json, text/event-stream')
  [[ -n "$sid" ]] && args+=(-H "mcp-session-id: $sid")
  local h; for h in "${hdrs[@]}"; do args+=(-H "$h"); done
  curl "${args[@]}" -d "$body"
}
rpc() { sed -n 's/^data: //p; /^{/p' "$1" | tail -1; }

printf 'case\tinit\tcall\tresult\n' > "$OUT/results.tsv"
for c in "${want[@]}"; do
  hdrs=()
  [[ "$c" == jwtkey-* ]] || hdrs+=("x-portkey-api-key: $KEY")
  [[ -n "${EXTRA:-}" ]] && hdrs+=("$EXTRA")
  while IFS= read -r h; do [[ -n "$h" ]] && hdrs+=("$h"); done < <(case_hdrs "$c")
  init='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"jwtprobe","version":"0"}}}'
  ic=$(post "$c" init "" "$init")
  sid=$(grep -i '^mcp-session-id:' "$OUT/$c-init.headers" | awk '{print $2}' | tr -d '\r' || true)
  cc=-
  if [[ "$ic" == 200 ]]; then
    post "$c" notif "$sid" '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null
    if [[ "${METHOD:-}" == tools/list ]]; then call='{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
    else call=$(jq -cn --arg t "${TOOL:-whoami}" --argjson a "${ARGS:-{\}}" '{jsonrpc:"2.0",id:2,method:"tools/call",params:{name:$t,arguments:$a}}'); fi
    cc=$(post "$c" call "$sid" "$call")
    # identity headers the upstream received (whoami), else the JSON-RPC error or result
    res=$(rpc "$OUT/$c-call.body" | jq -c '.error // (.result.content[0].text | fromjson? | with_entries(select(.key | test("^x-user|^x-fwd")))) // .result' 2>/dev/null | cut -c1-400)
  else
    res=$(head -c 300 "$OUT/$c-init.body")
  fi
  printf '%s\t%s\t%s\t%s\n' "$c" "$ic" "$cc" "$res" | tee -a "$OUT/results.tsv"
done
