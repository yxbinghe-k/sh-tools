#!/usr/bin/env bash
PROXY_HTTP="http://127.0.0.1:8118"
PROXY_SOCKS="socks5h://127.0.0.1:10808"
PROBE="https://www.debian.org/"

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo "请在当前 Bash shell 中加载此脚本：source ${BASH_SOURCE[0]}" >&2
  exit 2
fi
unset_proxy_env() {
  unset http_proxy https_proxy all_proxy no_proxy
  unset HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY
}

ACTIVE_PROXY=""

if curl --silent --show-error --head --fail \
  --connect-timeout 2 --max-time 6 --proxy "$PROXY_SOCKS" --noproxy '' \
  "$PROBE" >/dev/null 2>&1; then
  ACTIVE_PROXY="$PROXY_SOCKS"
  echo "🌐 首选 SOCKS5 代理可用：$PROXY_SOCKS"
elif curl --silent --show-error --head --fail \
  --connect-timeout 2 --max-time 6 --proxy "$PROXY_HTTP" --noproxy '' \
  "$PROBE" >/dev/null 2>&1; then
  ACTIVE_PROXY="$PROXY_HTTP"
  echo "🌐 SOCKS5 不可用，改用 Privoxy HTTP 代理：$PROXY_HTTP"
fi

if [[ -n "$ACTIVE_PROXY" ]]; then
  export http_proxy="$ACTIVE_PROXY"
  export https_proxy="$ACTIVE_PROXY"
  export all_proxy="$ACTIVE_PROXY"
  export HTTP_PROXY="$ACTIVE_PROXY"
  export HTTPS_PROXY="$ACTIVE_PROXY"
  export ALL_PROXY="$ACTIVE_PROXY"
  unset no_proxy NO_PROXY
elif curl --silent --show-error --head --fail \
  --connect-timeout 2 --max-time 4 --noproxy '*' \
  "$PROBE" >/dev/null 2>&1; then
  echo "✅ SOCKS5 和 Privoxy 不可用，但直连可用；已清除代理环境变量"
  unset_proxy_env
else
  echo "⚠️ SOCKS5、Privoxy 和直连均不可用。请先启动代理软件；未更改现有代理环境变量。" >&2
fi
