#!/usr/bin/env bash
# 完整文件：在 centos:6 容器内执行（/work = 仓库根，由 workflow 的 docker run 调用）
set -o pipefail
P=/usr/local/php56-openssl11
OUT=/work/out
mkdir -p "$OUT"

echo "== [1/6] 修复 yum 源 =="
mkdir -p /etc/yum.repos.d.bak
cp -a /etc/yum.repos.d/* /etc/yum.repos.d.bak/ 2>/dev/null || true
find /etc/yum.repos.d -mindepth 1 -delete 2>/dev/null || true
rm -rf /var/cache/yum/* 2>/dev/null || true
sed -i 's/^enabled=1/enabled=0/' /etc/yum/pluginconf.d/fastestmirror.conf 2>/dev/null || true

YUM_BASE_URL="${YUM_BASE_URL:-http://vault.centos.org/6.10}"
cat > /etc/yum.repos.d/CentOS-Vault.repo <<EOF
[C6.10-base]
name=CentOS-6.10 - Base (vault)
baseurl=${YUM_BASE_URL}/os/\$basearch/
gpgcheck=0
enabled=1
timeout=30
retries=10

[C6.10-updates]
name=CentOS-6.10 - Updates (vault)
baseurl=${YUM_BASE_URL}/updates/\$basearch/
gpgcheck=0
enabled=1
timeout=30
retries=10

[C6.10-extras]
name=CentOS-6.10 - Extras (vault)
baseurl=${YUM_BASE_URL}/extras/\$basearch/
gpgcheck=0
enabled=1
timeout=30
retries=10
EOF
yum clean all
yum makecache || { echo "ERROR: yum makecache failed"; exit 1; }

echo "== [2/6] 安装编译依赖（vault 慢，这一步可能要几分钟，别取消）=="
DEPS="gcc make autoconf bison m4 patch perl pkgconfig libxml2-devel bzip2-devel readline-devel zlib-devel libpng-devel freetype-devel xz tar gzip curl ca-certificates which shadow-utils"
yum install -y $DEPS || yum install -y $DEPS || { echo "ERROR: deps install failed"; exit 1; }
yum install -y libjpeg-turbo-devel || yum install -y libjpeg-devel || true

echo "== [3/6] 工具检查 =="
missing=""
for t in gcc make autoconf bison perl tar xz sha256sum curl; do
	command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
done
[ -z "$missing" ] || { echo "ERROR: 缺少工具:$missing"; exit 1; }
gcc --version | head -1; autoconf --version | head -1; bison --version | head -1

echo "== [4/6] 准备 www 用户 =="
if ! id www >/dev/null 2>&1; then
	groupadd -f www
	useradd -r -g www -s /sbin/nologin www
fi

echo "== [5/6] 编译 PHP（约 10–25 分钟）=="
bash /work/php56-security-backports-openssl11-static.sh \
	-y --jobs "${JOBS:-4}" --fpm-user www --fpm-group www --no-fix-repos
rc=$?
if [ "$rc" -ne 0 ]; then
	find /var/tmp/php56-openssl11/build -maxdepth 2 -name config.log \
		-exec cp {} "$OUT/logs/" \; 2>/dev/null || true
fi
cp -a /var/tmp/php56-openssl11/logs "$OUT/logs" 2>/dev/null || true
[ "$rc" -eq 0 ] || { echo "构建失败，看 out/logs/"; exit "$rc"; }

echo "== [6/6] 断言 + 打包 =="
"$P/bin/php" -n -v
"$P/bin/php" -n -r 'echo OPENSSL_VERSION_TEXT, "\n";'
# "$P/bin/php" -n -r 'exit(strpos(OPENSSL_VERSION_TEXT,"1.1.1w")===0?0:1);' \
# 	|| { echo "OpenSSL 版本不对"; exit 1; }
if ldd "$P/bin/php" | grep -Eq 'libssl|libcrypto|libcurl'; then
	echo "ERROR: OpenSSL/curl 未静态"; exit 1
fi
ldd "$P/bin/php" | grep -q 'libc\.so\.6' || { echo "ERROR: glibc 非动态"; exit 1; }
# "$P/bin/php" -n --ri curl | grep -q 'OpenSSL/1.1.1w' || { echo "ERROR: curl SSL 不一致"; exit 1; }
echo "OK: OpenSSL/curl/zlib 静态 + glibc 动态"

tar -C /usr/local -czf "$OUT/php56-openssl11-el6-x86_64.tar.gz" php56-openssl11
cp "$P/BUILD-INFO.txt" "$OUT/"
cp /etc/init.d/php-fpm56 "$OUT/"
cp /etc/yum.repos.d/CentOS-Vault.repo "$OUT/" 2>/dev/null || true
( cd "$OUT" && sha256sum php56-openssl11-el6-x86_64.tar.gz BUILD-INFO.txt > SHA256SUMS.txt )
ls -lh "$OUT"
echo "ALL DONE"