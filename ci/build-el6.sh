#!/usr/bin/env bash
set -e
P=/usr/local/php56-openssl11
OUT=/work/out
mkdir -p "$OUT"

echo "== [1/6] Fixing yum repos =="
for f in /etc/yum.repos.d/*.repo; do
    [ -f "$f" ] && sed -i 's/^enabled=1/enabled=0/' "$f"
done

cat > /etc/yum.repos.d/CentOS-Vault.repo <<'EOF'
[C6.10-base]
name=CentOS-6.10 - Base (vault)
baseurl=http://vault.centos.org/6.10/os/$basearch/
gpgcheck=0
enabled=1

[C6.10-updates]
name=CentOS-6.10 - Updates (vault)
baseurl=http://vault.centos.org/6.10/updates/$basearch/
gpgcheck=0
enabled=1

[C6.10-extras]
name=CentOS-6.10 - Extras (vault)
baseurl=http://vault.centos.org/6.10/extras/$basearch/
gpgcheck=0
enabled=1
EOF

rm -rf /var/cache/yum/* /var/lib/yum/yumdb/* 2>/dev/null || true
sed -i 's/^enabled=1/enabled=0/' /etc/yum/pluginconf.d/fastestmirror.conf 2>/dev/null || true
yum clean all
yum makecache

echo "== [2/6] Installing build tools (core) =="
yum install -y gcc gcc-c++ make autoconf bison m4 patch perl pkgconfig tar gzip which shadow-utils || {
    echo "ERROR: core tools install failed"; yum install -y gcc; exit 1;
}

echo "== [3/6] Installing development libraries =="
yum install -y zlib-devel libxml2-devel bzip2-devel readline-devel || true
yum install -y xz curl ca-certificates || true
yum install -y libjpeg-turbo-devel || yum install -y libjpeg-devel || true
yum install -y libpng-devel freetype-devel || true

echo "== [4/6] Verifying tools =="
MISSING=""
for t in gcc make autoconf bison perl xz sha256sum curl tar patch; do
    if command -v "$t" >/dev/null; then
        echo "OK: $t"
    else
        echo "MISSING: $t"
        MISSING="$MISSING $t"
    fi
done

if [ -n "$MISSING" ]; then
    echo "ERROR: Missing tools:$MISSING"
    echo "Trying emergency install..."
    for t in $MISSING; do
        case "$t" in
            gcc) yum install -y gcc ;;
            make) yum install -y make ;;
            autoconf) yum install -y autoconf ;;
            bison) yum install -y bison ;;
            perl) yum install -y perl ;;
            xz) yum install -y xz ;;
            sha256sum) yum install -y coreutils ;;
            curl) yum install -y curl ;;
            tar) yum install -y tar ;;
            patch) yum install -y patch ;;
        esac
    done
    # Re-check
    for t in $MISSING; do
        command -v "$t" >/dev/null || { echo "STILL MISSING: $t"; exit 1; }
    done
fi

echo "== [5/6] Creating www user =="
if ! id www >/dev/null 2>&1; then
    groupadd -f www
    useradd -r -g www -s /sbin/nologin www
fi

echo "== [6/6] Running build script =="
bash /work/php56-security-backports-openssl11-static.sh \
    -y --jobs "${JOBS:-4}" --fpm-user www --fpm-group www --no-fix-repos
rc=$?

cp -a /var/tmp/php56-openssl11/logs "$OUT/logs" 2>/dev/null || true
[ "$rc" -eq 0 ] || { echo "Build failed"; exit "$rc"; }

echo "== Post-build verification =="
"$P/bin/php" -n -r 'exit(strpos(OPENSSL_VERSION_TEXT,"1.1.1w")===0?0:1);' \
    || { echo "OpenSSL is not 1.1.1w"; exit 1; }
if ldd "$P/bin/php" | grep -Eq 'libssl|libcrypto|libcurl'; then
    echo "ERROR: OpenSSL/curl not static"; exit 1
fi
ldd "$P/bin/php" | grep -q 'libc\.so\.6' || { echo "ERROR: glibc not dynamic"; exit 1; }
"$P/bin/php" -n --ri curl | grep -q 'OpenSSL/1.1.1w' \
    || { echo "ERROR: curl SSL mismatch"; exit 1; }
echo "OK: All checks passed"

echo "== Packaging =="
tar -C /usr/local -czf "$OUT/php56-openssl11-el6-x86_64.tar.gz" php56-openssl11
cp "$P/BUILD-INFO.txt" "$OUT/"
cp /etc/init.d/php-fpm56 "$OUT/"
cp /etc/yum.repos.d/CentOS-Vault.repo "$OUT/" 2>/dev/null || true
( cd "$OUT" && sha256sum php56-openssl11-el6-x86_64.tar.gz BUILD-INFO.txt > SHA256SUMS.txt )
ls -lh "$OUT"