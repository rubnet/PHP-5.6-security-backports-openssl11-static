#!/usr/bin/env bash
set -o pipefail
P=/usr/local/php56-openssl11
OUT=/work/out
mkdir -p "$OUT"

echo "== [diag] yum repos before fix =="
ls -la /etc/yum.repos.d/ || true
cat /etc/yum.repos.d/CentOS-Base.repo 2>/dev/null | head -20 || echo "(no CentOS-Base.repo)"

# ---------- 强制修复 yum 源（不依赖主脚本的判断） ----------
mkdir -p /etc/yum.repos.d.bak
cp -a /etc/yum.repos.d/*.repo /etc/yum.repos.d.bak/ 2>/dev/null || true

# 把所有现有 repo 禁用，避免 mirrorlist 干扰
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

echo "== [diag] yum repos after fix =="
cat /etc/yum.repos.d/CentOS-Vault.repo
yum clean all
yum makecache || { echo "ERROR: yum makecache failed"; exit 1; }

# 预装关键工具，失败就立刻停，不要等到主脚本才报错
yum install -y gcc make autoconf bison m4 patch perl pkgconfig \
    libxml2-devel bzip2-devel readline-devel zlib-devel \
    xz tar gzip curl ca-certificates which shadow-utils || {
    echo "ERROR: base deps install failed"; exit 1;
}
# libjpeg 单独处理，不影响主流程
yum install -y libjpeg-turbo-devel || yum install -y libjpeg-devel || true

echo "== [diag] tool check =="
for t in gcc make autoconf bison perl xz sha256sum curl; do
    command -v "$t" >/dev/null && echo "OK: $t" || echo "MISSING: $t"
done

# ---------- 创建 www 用户（与宝塔/lnmp 一致） ----------
if ! id www >/dev/null 2>&1; then
    groupadd -f www
    useradd -r -g www -s /