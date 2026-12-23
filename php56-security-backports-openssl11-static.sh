#!/usr/bin/env bash
#
# php56-security-backports-openssl11-static.sh
# 在 CentOS 6 上编译 PHP-5.6-security-backports-openssl11（OpenSSL 1.1.1 静态链接版）
# 改自 lizhipay/php 的 php-security-update.sh（CVE-2026-109618/109619 修复思路），
# 区别：不再原地修补，而是全新编译一个独立 prefix。
#
#   PHP    : github.com/shivammathur/php-src-backports
#            分支 PHP-5.6-security-backports-openssl11 (5.6.40 + 安全backport + OpenSSL1.1兼容)
#   OpenSSL: 1.1.1w  no-shared no-asm 静态库（no-asm 适配 CentOS6 的老 binutils）
#   curl   : 8.6.0   静态 libcurl.a，链接同一份 OpenSSL，避免双 OpenSSL 冲突
#   zlib   : 1.3.1   静态 libz.a
#
# 用法: bash php56-security-backports-openssl11-static.sh [--check] [-y]
#        [--prefix DIR] [--jobs N] [--port N] [--fpm-user U] [--fpm-group G]
#        [--without-curl] [--without-gd] [--with-mcrypt] [--force-prefix]
#        [--no-fix-repos] [--clean]
# 环境变量:
#   SRC_DIR       离线源码包目录，默认 /var/tmp/php56-openssl11/src
#   GITHUB_PROXY  GitHub 下载代理前缀，如 https://ghproxy.net/
#   BACKPORT_REF  分支/commit，默认 PHP-5.6-security-backports-openssl11
#   ZLIB_VER      1.3.1(默认) 或 1.4

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
LC_ALL=C
export PATH LC_ALL
set -o pipefail
umask 022

BACKPORT_REF=${BACKPORT_REF:-PHP-5.6-security-backports-openssl11}
ZLIB_VER=${ZLIB_VER:-1.3.1}
PREFIX=/usr/local/php56-openssl11
WORK_DIR=/var/tmp/php56-openssl11
BACKUP_DIR=/var/backups/php56-openssl11
FPM_PORT=9056
FPM_USER="" FPM_GROUP=""
JOBS="" CHECK_ONLY=0 ASSUME_YES=0 FORCE_PREFIX=0 NO_FIX_REPOS=0 CLEAN=0
WITH_CURL=1 WITH_GD=1 WITH_MCRYPT=0
IS_EL6=0 IS_TTY=0
RUN_ID=$(date +%Y%m%d-%H%M%S)
MAIN_LOG=/dev/null
C_RED="" C_GREEN="" C_YELLOW="" C_CYAN="" C_RESET=""

info(){ printf '%s[信息]%s %s\n' "$C_CYAN" "$C_RESET" "$*"; }
ok()  { printf '%s[成功]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn(){ printf '%s[警告]%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; }
err() { printf '%s[错误]%s %s\n' "$C_RED" "$C_RESET" "$*"; }
die() { err "$*"; exit 1; }
sha256_of(){ sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
gh_url(){ printf '%s%s' "${GITHUB_PROXY:-}" "$1"; }

usage(){ sed -n '2,25p' "$0"; exit 0; }

parse_args(){
	while [ $# -gt 0 ]; do
		case "$1" in
			--check) CHECK_ONLY=1 ;;
			-y|--yes) ASSUME_YES=1 ;;
			--prefix) shift; PREFIX=${1:?} ;;
			--jobs) shift; JOBS=${1:?} ;;
			--port) shift; FPM_PORT=${1:?} ;;
			--fpm-user) shift; FPM_USER=${1:?} ;;
			--fpm-group) shift; FPM_GROUP=${1:?} ;;
			--without-curl) WITH_CURL=0 ;;
			--without-gd) WITH_GD=0 ;;
			--with-mcrypt) WITH_MCRYPT=1 ;;
			--force-prefix) FORCE_PREFIX=1 ;;
			--no-fix-repos) NO_FIX_REPOS=1 ;;
			--clean) CLEAN=1 ;;
			-h|--help) usage ;;
			*) die "未知参数：$1（--help 看用法）" ;;
		esac
		shift
	done
	[[ "$JOBS" =~ ^[1-9][0-9]?$|^$ ]] || die "--jobs 必须是正整数"
	[[ "$FPM_PORT" =~ ^[0-9]+$ ]] || die "--port 必须是数字"
	case "$ZLIB_VER" in 1.3.1|1.4) ;; *) die "ZLIB_VER 仅支持 1.3.1 / 1.4" ;; esac
}

preflight(){
	[ "$(id -u)" = 0 ] || die "请用 root 执行"
	[ "$(uname -s)" = Linux ] || die "只支持 Linux"
	command -v yum >/dev/null 2>&1 || die "本脚本面向 yum 系（CentOS 6/7）"
	[ -t 1 ] && IS_TTY=1
	if [ "$IS_TTY" = 1 ]; then
		C_RED=$'\033[31m' C_GREEN=$'\033[32m' C_YELLOW=$'\033[33m' C_CYAN=$'\033[36m' C_RESET=$'\033[0m'
	fi
	grep -q 'release 6' /etc/redhat-release 2>/dev/null && IS_EL6=1
	SRC_DIR=${SRC_DIR:-$WORK_DIR/src}
	BUILD_DIR=$WORK_DIR/build
	DEPS=$WORK_DIR/deps
	LOG_DIR=$WORK_DIR/logs
	mkdir -p "$SRC_DIR" "$BUILD_DIR" "$LOG_DIR" "$BACKUP_DIR" || die "无法创建工作目录"
	chmod 700 "$BACKUP_DIR"
	MAIN_LOG=$LOG_DIR/build-$RUN_ID.log
	exec > >(tee >(sed -u 's/\x1b\[[0-9;]*[A-Za-z]//g' >>"$MAIN_LOG")) 2>&1
	exec 9>/var/run/php56-openssl11.lock
	if command -v flock >/dev/null 2>&1; then
		flock -n 9 || die "已有另一个构建在运行"
	fi
	local free
	free=$(df -Pm "$WORK_DIR" | awk 'NR==2{print $4}')
	[ "${free:-0}" -ge 2048 ] || die "$WORK_DIR 剩余空间不足 2GB"
}

fix_vault_repos(){
	[ "$IS_EL6" = 1 ] || return 0
	[ "$NO_FIX_REPOS" = 1 ] && return 0
	[ -f /etc/yum.repos.d/CentOS-Vault.repo ] && return 0
	info "CentOS 6 已 EOL，切换 yum 源到 vault.centos.org（原 repo 备份到 $BACKUP_DIR/yum-repos/）"
	mkdir -p "$BACKUP_DIR/yum-repos"
	cp -a /etc/yum.repos.d/CentOS-*.repo "$BACKUP_DIR/yum-repos/" 2>/dev/null
	[ -f /etc/yum.repos.d/CentOS-Base.repo ] && \
		sed -i 's/^enabled=1/enabled=0/' /etc/yum.repos.d/CentOS-Base.repo
	cat > /etc/yum.repos.d/CentOS-Vault.repo <<'EOF'
[C6.10-base]
name=CentOS-6.10 - Base (vault)
baseurl=http://vault.centos.org/6.10/os/$basearch/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-6
enabled=1

[C6.10-updates]
name=CentOS-6.10 - Updates (vault)
baseurl=http://vault.centos.org/6.10/updates/$basearch/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-6
enabled=1

[C6.10-extras]
name=CentOS-6.10 - Extras (vault)
baseurl=http://vault.centos.org/6.10/extras/$basearch/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-6
enabled=1
EOF
	yum clean all >>"$MAIN_LOG" 2>&1
}

install_deps(){
	info "安装编译依赖（yum）…"
	local pkgs="gcc make autoconf bison m4 patch perl pkgconfig libxml2-devel bzip2-devel readline-devel zlib-devel xz tar gzip curl ca-certificates which"
	[ "$WITH_GD" = 1 ] && pkgs="$pkgs libpng-devel freetype-devel"
	yum install -y -q $pkgs >>"$MAIN_LOG" 2>&1 || warn "部分包安装失败，稍后按缺失项报错"
	if [ "$WITH_GD" = 1 ]; then
		yum install -y -q libjpeg-turbo-devel >>"$MAIN_LOG" 2>&1 || \
		yum install -y -q libjpeg-devel >>"$MAIN_LOG" 2>&1 || warn "libjpeg 开发包安装失败"
	fi
	local c missing=""
	for c in gcc make autoconf bison perl tar xz sha256sum curl; do
		command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
	done
	[ -z "$missing" ] || die "缺少工具：$missing（先修好 yum 源，或 --no-fix-repos 后手动装）"
	local acv
	acv=$(autoconf --version | head -1 | grep -oE '[0-9]+\.[0-9]+' | head -1)
	case "$acv" in
		2.59|2.6[0-9]) ;;
		*) die "PHP 5.6 buildconf 需要 autoconf 2.59–2.69，当前 $acv" ;;
	esac
	[ "$WITH_MCRYPT" = 1 ] && [ -f /usr/include/mcrypt.h ] || \
		{ [ "$WITH_MCRYPT" = 1 ] && die "--with-mcrypt 需要先装 libmcrypt-devel（EPEL6 归档源）"; }
}

decide_jobs(){
	[ -n "$JOBS" ] && return 0
	local cpu mem
	cpu=$(nproc 2>/dev/null || grep -c ^processor /proc/cpuinfo); cpu=${cpu:-1}
	mem=$(awk '/^MemFree:/{f=$2}/^Cached:/{c=$2}/^SwapFree:/{s=$2}END{print int((f+c+s)/1024)}' /proc/meminfo)
	JOBS=$(( ${mem:-1024} / 512 )); [ "$JOBS" -lt 1 ] && JOBS=1
	[ "$JOBS" -gt "$cpu" ] && JOBS=$cpu
}

# 下载并校验（已经存在且 SHA256 对就复用，支持离线）
fetch_verify(){
	local name=$1 sha=$2; shift 2
	local f=$SRC_DIR/$name u
	if [ -f "$f" ] && [ "$(sha256_of "$f")" = "$sha" ]; then
		ok "复用本地 $name"; return 0
	fi
	for u in "$@"; do
		info "下载 $u"
		if curl -fSL --connect-timeout 15 --retry 3 -o "$f.part" "$u" >>"$MAIN_LOG" 2>&1; then
			if [ "$(sha256_of "$f.part")" = "$sha" ]; then
				mv "$f.part" "$f"; ok "SHA256 校验通过：$name"; return 0
			fi
			warn "SHA256 不匹配，丢弃重试"; rm -f "$f.part"
		fi
	done
	die "$name 下载/校验失败。可在别的机器下载后放到 $SRC_DIR/ 再跑。SHA256=$sha"
}

fetch_all(){
	local zsha zurl
	case "$ZLIB_VER" in
		1.3.1) zsha=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23
		       zurl=https://zlib.net/fossils/zlib-1.3.1.tar.gz ;;
		1.4)   zsha=02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584
		       zurl=https://zlib.net/zlib-1.4.tar.gz ;;
	esac
	fetch_verify "zlib-$ZLIB_VER.tar.gz" "$zsha" "$zurl"
	fetch_verify openssl-1.1.1w.tar.gz \
		cf3098950cb4d853ad95c0841f1f9c6d3dc102dccfcacd521d93925208b76ac8 \
		https://www.openssl.org/source/old/1.1.1/openssl-1.1.1w.tar.gz \
		"$(gh_url https://github.com/openssl/openssl/releases/download/OpenSSL_1_1_1w/openssl-1.1.1w.tar.gz)"
	if [ "$WITH_CURL" = 1 ]; then
		fetch_verify curl-8.6.0.tar.xz \
			3ccd55d91af9516539df80625f818c734dc6f2ecf9bada33c76765e99121db15 \
			https://curl.se/download/curl-8.6.0.tar.xz \
			"$(gh_url https://github.com/curl/curl/releases/download/curl-8_6_0/curl-8.6.0.tar.xz)"
	fi
	local f=$SRC_DIR/php-src-backports.tar.gz
	if [ -s "$f" ]; then
		ok "复用本地 PHP 源码包 $f"
	else
		local path="archive/refs/heads/$BACKPORT_REF.tar.gz"
		[[ "$BACKPORT_REF" =~ ^[0-9a-f]{40}$ ]] && path="archive/$BACKPORT_REF.tar.gz"
		info "下载 PHP 源码（分支 $BACKPORT_REF）"
		curl -fSL --connect-timeout 15 --retry 3 -o "$f" \
			"$(gh_url "https://github.com/shivammathur/php-src-backports/$path")" >>"$MAIN_LOG" 2>&1 || \
			die "PHP 源码下载失败。可设置 GITHUB_PROXY 或手动下载放到 $f"
	fi
	PHP_TARBALL_SHA=$(sha256_of "$f")
}

extract_all(){
	info "解压源码…"
	rm -rf "$BUILD_DIR/zlib-$ZLIB_VER" "$BUILD_DIR/openssl-1.1.1w" "$BUILD_DIR/curl-8.6.0"
	tar -xzf "$SRC_DIR/zlib-$ZLIB_VER.tar.gz" -C "$BUILD_DIR" || die "zlib 解压失败"
	tar -xzf "$SRC_DIR/openssl-1.1.1w.tar.gz" -C "$BUILD_DIR" || die "openssl 解压失败"
	if [ "$WITH_CURL" = 1 ]; then
		xz -dc "$SRC_DIR/curl-8.6.0.tar.xz" | tar -xf - -C "$BUILD_DIR" || die "curl 解压失败"
	fi
	local top
	top=$(tar -tzf "$SRC_DIR/php-src-backports.tar.gz" | head -1 | cut -d/ -f1)
	PHP_SRC_DIR=$BUILD_DIR/$top
	rm -rf "$PHP_SRC_DIR"
	tar -xzf "$SRC_DIR/php-src-backports.tar.gz" -C "$BUILD_DIR" || die "PHP 解压失败"
	grep -q 'PHP_VERSION "5.6.40"' "$PHP_SRC_DIR/main/php_version.h" || \
		die "源码不是 5.6.40，请确认 BACKPORT_REF/源码包是否正确"
	[ -f "$PHP_SRC_DIR/ext/openssl/openssl.c" ] || die "源码不完整"
}

run_step(){ # name, function
	local name=$1 log=$LOG_DIR/$1.log
	info "编译 $name（日志 $log）…"
	if ! "$2" >"$log" 2>&1; then
		err "$name 失败，日志末尾："
		tail -n 30 "$log" | sed 's/^/    /'
		die "$name 编译失败，完整日志：$log"
	fi
	ok "$name 完成"
}

build_zlib(){
	cd "$BUILD_DIR/zlib-$ZLIB_VER" || return 1
	CFLAGS="-O2 -fPIC" ./configure --prefix="$DEPS" --static &&
	make -j"$JOBS" && make install
}

build_openssl(){
	cd "$BUILD_DIR/openssl-1.1.1w" || return 1
	./config --prefix="$DEPS" --openssldir="$DEPS/ssl" \
		no-shared no-asm zlib \
		--with-zlib-include="$DEPS/include" --with-zlib-lib="$DEPS/lib" -fPIC &&
	make -j"$JOBS" && make install_sw
}

build_curl(){
	cd "$BUILD_DIR/curl-8.6.0" || return 1
	CPPFLAGS="-I$DEPS/include" LDFLAGS="-L$DEPS/lib" ./configure \
		--prefix="$DEPS" --disable-shared --enable-static \
		--with-openssl="$DEPS" --with-zlib="$DEPS" \
		--without-libidn2 --without-libpsl --without-nghttp2 \
		--without-brotli --without-zstd --without-libssh2 --without-libssh \
		--without-librtmp --without-gssapi --disable-ldap --disable-ldaps \
		--disable-manual --enable-threaded-resolver \
		--with-ca-bundle=/etc/pki/tls/certs/ca-bundle.crt \
		--with-random=/dev/urandom &&
	make -j"$JOBS" && make install
}

build_php(){
	cd "$PHP_SRC_DIR" || return 1
	./buildconf --force || return 1
	local args=(
		--prefix="$PREFIX"
		--with-config-file-path="$PREFIX/etc"
		--with-config-file-scan-dir="$PREFIX/etc/conf.d"
		--enable-fpm --with-fpm-user="$FPM_USER" --with-fpm-group="$FPM_GROUP"
		--with-openssl="$DEPS" --with-zlib="$DEPS" --with-libxml-dir=/usr
		--enable-mbstring --enable-sockets --enable-bcmath --enable-soap
		--enable-zip --with-bz2 --with-gettext --with-readline
		--with-mysql=mysqlnd --with-mysqli=mysqlnd --with-pdo-mysql=mysqlnd
		--enable-pcntl --enable-exif --enable-opcache --enable-cgi
		--enable-sysvsem --enable-sysvshm --enable-sysvmsg
		--disable-phpdbg --without-pear
	)
	[ "$WITH_CURL" = 1 ] && args+=(--with-curl="$DEPS")
	if [ "$WITH_GD" = 1 ]; then
		args+=(--with-gd --with-jpeg-dir=/usr --with-png-dir=/usr \
			--with-freetype-dir=/usr --enable-gd-native-ttf)
	fi
	[ "$WITH_MCRYPT" = 1 ] && args+=(--with-mcrypt)
	PKG_CONFIG_PATH="$DEPS/lib/pkgconfig" PATH="$DEPS/bin:$PATH" \
	./configure "${args[@]}" \
		CPPFLAGS="-I$DEPS/include" \
		LDFLAGS="-L$DEPS/lib" \
		LIBS="-lssl -lcrypto -lz -lpthread -ldl -lrt" &&
	make -j"$JOBS" && make install
}

post_install(){
	info "生成 php.ini / php-fpm.conf / init 脚本…"
	mkdir -p "$PREFIX/etc/conf.d" "$PREFIX/var/run" "$PREFIX/var/log"
	local ini=$PREFIX/etc/php.ini
	cp "$PHP_SRC_DIR/php.ini-production" "$ini"
	local extdir
	extdir=$("$PREFIX/bin/php" -n -r 'echo ini_get("extension_dir");')
	sed -i \
		-e "s|^extension_dir = .*|extension_dir = \"$extdir\"|" \
		-e 's|^;date.timezone =.*|date.timezone = Asia/Shanghai|' \
		-e 's|^expose_php = On|expose_php = Off|' \
		-e 's|^;cgi.fix_pathinfo=1|cgi.fix_pathinfo=0|' "$ini"
	cat >> "$ini" <<'EOF'

; ---- added by php56-openssl11-static build ----
openssl.cafile=/etc/pki/tls/certs/ca-bundle.crt
curl.cainfo=/etc/pki/tls/certs/ca-bundle.crt
mysqli.allow_local_infile=0
[opcache]
zend_extension=opcache.so
opcache.enable=1
opcache.enable_cli=0
opcache.memory_consumption=64
opcache.interned_strings_buffer=8
opcache.max_accelerated_files=4000
opcache.validate_timestamps=1
opcache.revalidate_freq=60
EOF
	local conf=$PREFIX/etc/php-fpm.conf
	cp "$PREFIX/etc/php-fpm.conf.default" "$conf"
	sed -i \
		-e "s|^user = .*|user = $FPM_USER|" \
		-e "s|^group = .*|group = $FPM_GROUP|" \
		-e "s|^listen = .*|listen = 127.0.0.1:$FPM_PORT|" \
		-e "s|^;pid = .*|pid = $PREFIX/var/run/php-fpm.pid|" \
		-e "s|^;error_log = .*|error_log = $PREFIX/var/log/php-fpm.log|" \
		-e "s|^pm.max_children = .*|pm.max_children = 10|" "$conf"
	if [ -f "$PHP_SRC_DIR/sapi/fpm/init.d.php-fpm" ]; then
		install -m 0755 "$PHP_SRC_DIR/sapi/fpm/init.d.php-fpm" /etc/init.d/php-fpm56
	else
		sed -e "s|@sbindir@|$PREFIX/sbin|g" -e "s|@sysconfdir@|$PREFIX/etc|g" \
			-e "s|@localstatedir@|$PREFIX/var|g" -e "s|@prefix@|$PREFIX|g" \
			-e "s|@exec_prefix@|$PREFIX|g" \
			"$PHP_SRC_DIR/sapi/fpm/init.d.php-fpm.in" > /etc/init.d/php-fpm56
		chmod 0755 /etc/init.d/php-fpm56
	fi
	command -v chkconfig >/dev/null 2>&1 && chkconfig --add php-fpm56 2>/dev/null
	local commit=""
	commit=$(curl -fsSL -m 15 \
		"https://api.github.com/repos/shivammathur/php-src-backports/commits/$BACKPORT_REF" \
		2>/dev/null | grep -m1 '"sha"' | cut -d'"' -f4)
	{
		echo "build_time: $(date '+%F %T')"
		echo "php: 5.6.40 + $BACKPORT_REF"
		echo "commit: ${commit:-unknown}"
		echo "php_tarball_sha256: $PHP_TARBALL_SHA"
		echo "openssl: 1.1.1w (static, no-asm)"
		echo "zlib: $ZLIB_VER (static)"
		[ "$WITH_CURL" = 1 ] && echo "curl: 8.6.0 (static, same OpenSSL)"
		echo "prefix: $PREFIX"
		echo "fpm: 127.0.0.1:$FPM_PORT user=$FPM_USER"
	} > "$PREFIX/BUILD-INFO.txt"
}

verify(){
	printf '\n== 验证链接方案 ==\n'
	"$PREFIX/bin/php" -n -v || die "php 无法运行"
	"$PREFIX/bin/php" -n -r 'echo "OpenSSL: ", OPENSSL_VERSION_TEXT, "\n";'
	if ldd "$PREFIX/bin/php" | grep -Eq 'libssl|libcrypto|libcurl'; then
		ldd "$PREFIX/bin/php" | grep -E 'libssl|libcrypto|libcurl'
		die "OpenSSL/curl 被动态链接了，方案不对"
	fi
	ldd "$PREFIX/bin/php" | grep -q 'libc\.so\.6' || die "glibc 应保持动态链接"
	ok "OpenSSL/curl/zlib 静态、glibc 动态，ldd 如下："
	ldd "$PREFIX/bin/php"
	if [ "$WITH_CURL" = 1 ]; then
		"$PREFIX/bin/php" -n --ri curl | grep -i 'SSL Version'
		if [ "${SKIP_TLS_TEST:-0}" != 1 ]; then
			"$PREFIX/bin/php" -n -r '
				$ch=curl_init("https://www.baidu.com/");
				curl_setopt_array($ch,array(CURLOPT_RETURNTRANSFER=>1,CURLOPT_TIMEOUT=>10,
					CURLOPT_CAINFO=>"/etc/pki/tls/certs/ca-bundle.crt"));
				$r=curl_exec($ch);
				echo $r===false ? ("TLS 测试失败: ".curl_error($ch)."\n") : "TLS OK\n";' || true
		fi
	fi
}

summary(){
	cat <<EOF

==================== 完成 ====================
PHP      : $PREFIX/bin/php        (5.6.40 + security backports)
php-fpm  : $PREFIX/sbin/php-fpm   监听 127.0.0.1:$FPM_PORT
ini      : $PREFIX/etc/php.ini    (扩展 ini 放 $PREFIX/etc/conf.d/)
服务     : service php-fpm56 start | stop | restart
开机启动 : chkconfig php-fpm56 on
构建信息 : $PREFIX/BUILD-INFO.txt
日志     : $MAIN_LOG

Nginx 指过来即可：fastcgi_pass 127.0.0.1:$FPM_PORT;
后续装扩展(redis 等)：$PREFIX/bin/phpize，静态依赖保留在 $DEPS
EOF
}

show_plan(){
	cat <<EOF
== 构建计划（--check，不做任何变更）==
系统     : $(cat /etc/redhat-release 2>/dev/null || uname -sr)
目标     : PHP 5.6.40 + $BACKPORT_REF（OpenSSL 1.1.1w / zlib $ZLIB_VER / curl 8.6.0 全静态链接）
安装到   : $PREFIX   fpm 127.0.0.1:$FPM_PORT
工作目录 : $WORK_DIR   离线包目录 $SRC_DIR
EL6 源   : $([ "$IS_EL6" = 1 ] && echo "将自动切换 vault.centos.org（--no-fix-repos 可跳过）" || echo 无需处理)
工具     : gcc=$(gcc --version 2>/dev/null | head -1) autoconf=$(autoconf --version 2>/dev/null | head -1) bison=$(bison --version 2>/dev/null | head -1)
说明     : git 源码不带 configure/Parser，需 autoconf 2.59–2.69 + bison（CentOS6 自带版本满足）
EOF
}

main(){
	parse_args "$@"
	preflight
	if [ "$CHECK_ONLY" = 1 ]; then show_plan; exit 0; fi
	if [ -e "$PREFIX/bin/php" ]; then
		if [ "$FORCE_PREFIX" = 1 ]; then
			pgrep -f "$PREFIX/sbin/php-fpm" >/dev/null 2>&1 && warn "旧 php-fpm 仍在运行，建议先停"
			mv "$PREFIX" "$BACKUP_DIR/prefix.old.$RUN_ID" || die "备份旧目录失败"
			ok "旧目录已备份到 $BACKUP_DIR/prefix.old.$RUN_ID"
		else
			die "$PREFIX 已存在 PHP。换 --prefix，或 --force-prefix（自动备份后覆盖）"
		fi
	fi
	if [ -z "$FPM_USER" ]; then
		local u
		for u in www nginx apache www-data nobody; do
			id "$u" >/dev/null 2>&1 && { FPM_USER=$u; break; }
		done
	fi
	[ -n "$FPM_GROUP" ] || FPM_GROUP=$(id -gn "$FPM_USER")
	cat <<EOF
即将编译：PHP 5.6.40 + 安全backport（$BACKPORT_REF）
静态 OpenSSL 1.1.1w + curl 8.6.0 + zlib $ZLIB_VER，安装到 $PREFIX
EOF
	if [ "$ASSUME_YES" != 1 ]; then
		printf '5 秒后开始（Ctrl-C 取消）…\n'; sleep 5
	fi
	fix_vault_repos
	install_deps
	decide_jobs
	info "并行数：$JOBS"
	fetch_all
	extract_all
	[ "$CLEAN" = 1 ] && rm -rf "$DEPS"
	if [ -f "$DEPS/lib/libssl.a" ] && [ -f "$DEPS/lib/libz.a" ] && \
		{ [ "$WITH_CURL" != 1 ] || [ -f "$DEPS/lib/libcurl.a" ]; }; then
		ok "复用已编译的静态依赖（--clean 可强制重编）"
	else
		rm -rf "$DEPS"
		run_step zlib build_zlib
		run_step openssl build_openssl
		[ "$WITH_CURL" = 1 ] && run_step curl build_curl
	fi
	run_step php build_php
	post_install
	verify
	summary
}
main "$@"