#!/usr/bin/env bash
# 安全读配置：只认 KEY=VALUE 行，不 source，避免"配置文件可写 = 任意命令执行"
# 用法：. ./conf.sh ; conf_load publish.conf RELAY TOKEN LOCAL WANT_PORT ...
# 行尾 # 之后的内容一律当注释（值里不要用 #）

conf_get() { # conf_get 文件 键
  local f=$1 k=$2 line key val
  [ -f "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|\#*) continue ;;
    esac
    line=${line%%#*}
    key=${line%%=*}
    [ "$key" = "$k" ] || continue
    val=${line#*=}
    val=${val#"${val%%[![:space:]]*}"}
    val=${val%"${val##*[![:space:]]}"}
    printf '%s' "$val"
    return 0
  done < "$f"
}

conf_load() { # conf_load 文件 变量名...
  local f=$1
  shift
  local k
  for k in "$@"; do
    eval "$k=\$(conf_get \"\$f\" \"\$k\")"
  done
}
