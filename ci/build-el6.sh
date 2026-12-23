#!/usr/bin/env bash
set -o pipefail
P=/usr/local/php56-openssl11
OUT=/work/out
mkdir -p "$OUT"

# 让产物 php-fpm 默认 user=www（与宝塔/lnmp 一致）；服务器上没有 www 再改
if ! id www >/dev/null 2>&1; then
	groupadd -f www
	useradd -r -g www -s /sbin/nologin www
fi

bash /work/php56-security-backports-openssl11-static.sh \
	-y --jobs "${JOBS:-4}" --fpm-user www --fpm-group www
rc=$?

# 成功失败都把日志带出去
cp -a /var/tmp/php56-openssl11/logs "$OUT/logs" 2>/dev/null || true
[ "$rc" -eq 0 ] || { echo "构建失败，看 out/logs/"; exit "$rc"; }

echo "== 链接方案复核 =="
"$P/bin/php" -n -r 'exit(strpos(OPENSSL_VERSION_TEXT,"1.1.1w")===0?0:1);' \
	|| { echo "OpenSSL 不是 1.1.1w"; exit 1; }
if ldd "$P/bin/php" | grep -Eq 'libssl|libcrypto|libcurl'; then
	echo "ERROR: OpenSSL/curl 未静态"; exit 1
fi
ldd "$P/bin/php" | grep -q 'libc\.so\.6' || { echo "ERROR: glibc 非动态"; exit 1; }
"$P/bin/php" -n --ri curl | grep -q 'OpenSSL/1.1.1w' \
	|| { echo "ERROR: curl 与 PHP 不是同一份 OpenSSL"; exit 1; }
echo "OK: OpenSSL/curl/zlib 静态 + glibc 动态"

echo "== 打包 =="
tar -C /usr/local -czf "$OUT/php56-openssl11-el6-x86_64.tar.gz" php56-openssl11
cp "$P/BUILD-INFO.txt" "$OUT/"
cp /etc/init.d/php-fpm56 "$OUT/"
cp /etc/yum.repos.d/CentOS-Vault.repo "$OUT/" 2>/dev/null || true
( cd "$OUT" && sha256sum php56-openssl11-el6-x86_64.tar.gz BUILD-INFO.txt > SHA256SUMS.txt )
ls -lh "$OUT"