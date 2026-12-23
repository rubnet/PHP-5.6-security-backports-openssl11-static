# ---------- 强制修复 yum 源（彻底清空重建，不依赖 sed） ----------
echo "== [diag] original yum repos =="
ls -la /etc/yum.repos.d/ || true

# 备份后彻底清空，避免任何残留 repo 干扰
mkdir -p /etc/yum.repos.d.bak
cp -a /etc/yum.repos.d/* /etc/yum.repos.d.bak/ 2>/dev/null || true
rm -f /etc/yum.repos.d/*.repo /etc/yum.repos.d/*.repo.* 2>/dev/null || true
# 有些镜像会把 repo 放在子目录或通过 plugin 注入，一并清理
find /etc/yum.repos.d -mindepth 1 -delete 2>/dev/null || true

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

# 同时干掉 fastestmirror 插件的缓存，它可能还记着旧的 mirrorlist
rm -rf /var/cache/yum/* /var/lib/yum/yumdb/* 2>/dev/null || true
sed -i 's/^enabled=1/enabled=0/' /etc/yum/pluginconf.d/fastestmirror.conf 2>/dev/null || true

echo "== [diag] cleaned yum repos =="
ls -la /etc/yum.repos.d/
cat /etc/yum.repos.d/CentOS-Vault.repo

yum clean all
yum makecache || { echo "ERROR: yum makecache failed"; cat /etc/yum.repos.d/*.repo; exit 1; }