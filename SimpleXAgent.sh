#!/usr/bin/env bash
# ==============================================================================
# SimpleXAgent.sh — وكيلك الذكي الشخصي المتكيف على SimpleX Chat (وكيلك - Agent)
# ==============================================================================
# المزايا الأساسية:
#   • خصوصية 100%: لا تخزين سحابي ولا أطراف خارجية — كل شيء محلي بين جهازك و SimpleX Chat.
#   • أمان 99.9%: عنوان اتصال لمرة واحدة فقط يُحذف فور أول اتصال ويُقفل الوكيل على المالك.
#   • ذكاء متكيف حسب التخصص والصلاحيات: مبرمج (صلاحيات تطوير واختبار عليا)، مصمم، مسوق، أو عام.
#   • أوامر سريعة تعمل حتى بدون AI: /add, /role, /skills, /jobs, /usage, /backup, /restore,
#     /restoresys, /rename, /rebio, /rephoto, /send, /files, /sysinfo, /exec, /help
#   • دعم Native Tool Calling (OpenAI / Anthropic / Gemini) + تنفيذ أدوات متعدد + احتياطي Ai H.
#   • حقيبة أدوات خفيفة وقوية للمبرمجين: edit_file جراحي، grep_search، list_dir، مهام خلفية، وبحث ويب.
#   • تطوير ذاتي موثوق ومستدام: لا يُمسح عند إعادة التشغيل، مع نسخة احتياطية قبل كل تعديل.
# ==============================================================================
set -uo pipefail

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
APP_HOME="${SIMPLEX_BOT_HOME:-${HOME}/.simplex_agent}"
DB_DIR="${APP_HOME}/db"
FILES_DIR="${APP_HOME}/files"
TMP_DIR="${APP_HOME}/tmp"
BACKUP_DIR="${APP_HOME}/backups"
SKILLS_DIR="${APP_HOME}/skills"
CONFIG_FILE="${APP_HOME}/agent_config.json"
STATE_FILE="${APP_HOME}/agent_state.json"
PORT="${SIMPLEX_BOT_PORT:-5225}"
DEFAULT_BOT_NAME="${SIMPLEX_BOT_NAME:-وكيلك - Agent}"

export PATH="${HOME}/.local/bin:${PATH}"

info() { printf '\033[1;36m[*]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; }
die()  { err "$@"; exit 1; }

is_termux() { [[ -n "${TERMUX_VERSION:-}" || -d "/data/data/com.termux/files/usr" ]]; }
has() { command -v "$1" >/dev/null 2>&1; }

detect_arch() {
  case "$(uname -m)" in
    aarch64|arm64) ARCH_TAG="aarch64" ;;
    x86_64|amd64)  ARCH_TAG="x86_64" ;;
    armv7l|armv7)  ARCH_TAG="armv7" ;;
    *) die "معمارية غير مدعومة: $(uname -m). المعماريات المدعومة: x86_64, aarch64, armv7." ;;
  esac
}

get_glibc_version() {
  local v=""
  if has getconf; then
    v=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}')
  fi
  if [[ -z "$v" ]] && has ldd; then
    v=$(ldd --version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+' | head -1)
  fi
  if [[ -z "$v" && -x /lib/x86_64-linux-gnu/libc.so.6 ]]; then
    v=$(/lib/x86_64-linux-gnu/libc.so.6 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+' | head -1)
  fi
  echo "${v:-0.0}"
}

glibc_at_least() {
  local need_major=$1 need_minor=$2
  local have
  have=$(get_glibc_version)
  local hmaj=${have%%.*} hmin=${have#*.}
  hmin=${hmin%%.*}
  (( hmaj > need_major )) || { (( hmaj == need_major )) && (( hmin >= need_minor )); }
}

detect_os() {
  case "$(uname -s)" in
    Linux)
      if is_termux; then OS_KIND="termux"; else OS_KIND="linux"; fi
      ;;
    Darwin)
      OS_KIND="macos"
      ;;
    *) die "نظام تشغيل غير مدعوم: $(uname -s). الأنظمة المدعومة: Linux, macOS, Termux." ;;
  esac
}

install_pkg() {
  local pkgs=("$@")
  local sudo_cmd=""
  [[ "${EUID:-$(id -u)}" -ne 0 ]] && has sudo && sudo_cmd="sudo"
  if has apt-get; then
    $sudo_cmd apt-get update -y && $sudo_cmd apt-get install -y "${pkgs[@]}" ca-certificates
  elif has dnf; then
    $sudo_cmd dnf install -y "${pkgs[@]}" ca-certificates
  elif has pacman; then
    $sudo_cmd pacman -Sy --noconfirm "${pkgs[@]}"
  elif has apk; then
    $sudo_cmd apk add --no-cache "${pkgs[@]}" ca-certificates
  elif has zypper; then
    $sudo_cmd zypper install -y "${pkgs[@]}"
  else
    die "تعذر إيجاد مدير حزم معروف. يرجى تثبيت الحزم التالية يدوياً: ${pkgs[*]}"
  fi
}

install_deps_termux() {
  local need=()
  has curl    || need+=(curl)
  has openssl || need+=(openssl)
  has python3 || need+=(python)
  has ffmpeg  || need+=(ffmpeg)
  if [[ ${#need[@]} -gt 0 ]]; then
    info "تثبيت التبعيات في Termux: ${need[*]}"
    pkg install -y "${need[@]}" || die "فشل تثبيت ${need[*]} عبر pkg"
  fi
  if ! pkg list-installed 2>/dev/null | grep -q "^glibc-repo/"; then
    info "تثبيت glibc-repo..."
    pkg install -y glibc-repo || die "فشل تثبيت glibc-repo"
    pkg update -y >/dev/null 2>&1 || true
  fi
  if ! pkg list-installed 2>/dev/null | grep -q "^glibc-runner/"; then
    info "تثبيت glibc-runner..."
    pkg install -y glibc-runner || die "فشل تثبيت glibc-runner"
  fi
  local glibs=(openssl-glibc zlib-glibc ca-certificates-glibc libgmp-glibc gmp-glibc ncurses-glibc numactl-glibc libnuma-glibc)
  local inst=()
  for p in "${glibs[@]}"; do
    if apt-cache show "$p" >/dev/null 2>&1 && ! pkg list-installed 2>/dev/null | grep -q "^${p}/"; then
      inst+=("$p")
    fi
  done
  [[ ${#inst[@]} -gt 0 ]] && pkg install -y "${inst[@]}" >/dev/null 2>&1 || true
  mkdir -p "${PREFIX}/etc" "${PREFIX}/glibc/etc"
  [[ -s "${PREFIX}/etc/resolv.conf" ]] || printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "${PREFIX}/etc/resolv.conf"
  [[ -s "${PREFIX}/glibc/etc/resolv.conf" ]] || cp "${PREFIX}/etc/resolv.conf" "${PREFIX}/glibc/etc/resolv.conf"
}

install_deps_linux() {
  local missing=()
  has curl    || missing+=(curl)
  has openssl || missing+=(openssl)
  has python3 || missing+=(python3)
  has ffmpeg  || missing+=(ffmpeg)
  if ! glibc_at_least 2 35; then
    has git        || missing+=(git)
    has make       || missing+=(build-essential)
    has pkg-config || missing+=(pkg-config)
  fi
  [[ ${#missing[@]} -eq 0 ]] && return 0
  info "تثبيت التبعيات الناقصة: ${missing[*]}"
  install_pkg "${missing[@]}" || die "فشل تثبيت التبعيات: ${missing[*]}. يرجى تثبيتها يدوياً ثم إعادة المحاولة."
}

install_deps_macos() {
  for c in curl python3 ffmpeg; do
    if ! has "$c"; then
      if has brew; then
        brew install "$c" || die "فشل تثبيت $c عبر Homebrew"
      else
        die "الأداة $c غير مثبتة. ثبّت Homebrew ثم نفّذ: brew install $c"
      fi
    fi
  done
}

ensure_voice_tts_pkg() {
  if has python3 && ! python3 -c "import edge_tts" >/dev/null 2>&1; then
    if has pip3; then
      pip3 install --user --quiet edge-tts >/dev/null 2>&1 || true
    elif python3 -m pip --version >/dev/null 2>&1; then
      python3 -m pip install --user --quiet edge-tts >/dev/null 2>&1 || true
    fi
  fi
}

install_deps() {
  case "$OS_KIND" in
    termux) install_deps_termux ;;
    linux)  install_deps_linux ;;
    macos)  install_deps_macos ;;
  esac
  ensure_voice_tts_pkg
}

# ==================== بناء simplex-chat من المصدر عند الحاجة ====================
build_simplex_from_source() {
  local target="${HOME}/.local/bin/simplex-chat"
  local build_dir="${TMP_DIR}/simplex-build"
  mkdir -p "$(dirname "$target")" "$build_dir"

  if has docker; then
    info "بناء simplex-chat من المصدر عبر Docker (قد يستغرق عدة دقائق)..."
    local base_image="ubuntu:22.04"
    if ! glibc_at_least 2 28; then
      base_image="haskell:8.10.7-stretch"
    fi
    local dockerfile="${build_dir}/Dockerfile"
    cat > "$dockerfile" <<'DOCKER'
ARG BASE_IMAGE
FROM ${BASE_IMAGE} AS build
RUN apt-get update && apt-get install -y \
    curl git build-essential libgmp3-dev zlib1g-dev libssl-dev \
    llvm-12 llvm-12-dev libnuma-dev pkg-config ca-certificates
ENV BOOTSTRAP_HASKELL_GHC_VERSION=9.6.3
ENV BOOTSTRAP_HASKELL_CABAL_VERSION=3.10.1.0
RUN curl --proto '=https' --tlsv1.2 -sSf https://get-ghcup.haskell.org | \
    BOOTSTRAP_HASKELL_NONINTERACTIVE=1 sh
ENV PATH="/root/.cabal/bin:/root/.ghcup/bin:${PATH}"
RUN ghcup install ghc 9.6.3 && ghcup install cabal 3.10.1.0 && \
    ghcup set ghc 9.6.3 && ghcup set cabal 3.10.1.0
WORKDIR /project
RUN git clone --depth 1 --branch stable https://github.com/simplex-chat/simplex-chat.git . && \
    cp ./scripts/cabal.project.local.linux ./cabal.project.local && \
    cabal update && cabal install exe:simplex-chat
RUN bin=$(find /root/.cabal/bin -name "simplex-chat" -type f -executable | head -1) && \
    cp "$bin" /simplex-chat && strip /simplex-chat
FROM scratch AS export
COPY --from=build /simplex-chat /
DOCKER
    DOCKER_BUILDKIT=1 docker build \
      --build-arg BASE_IMAGE="$base_image" \
      --output "$build_dir/out" \
      -f "$dockerfile" "$build_dir" \
      || die "فشل بناء simplex-chat عبر Docker"

    if [[ -f "${build_dir}/out/simplex-chat" ]]; then
      mv "${build_dir}/out/simplex-chat" "$target"
      chmod 755 "$target"
      ok "تم بناء simplex-chat من المصدر (Docker)."
      return 0
    fi
    die "لم يتم العثور على الثنائي بعد البناء."
  fi

  warn "Docker غير متوفر — محاولة البناء المباشر عبر Haskell Stack..."
  if ! has stack; then
    info "تثبيت Haskell Stack..."
    curl -sSL https://get.haskellstack.org/ | sh || die "فشل تثبيت stack"
  fi
  has git || install_pkg git
  ( cd "$build_dir" && \
    rm -rf simplex-chat && \
    git clone --depth 1 --branch stable https://github.com/simplex-chat/simplex-chat.git && \
    cd simplex-chat && \
    stack setup && \
    stack install \
  ) || die "فشل البناء المباشر عبر stack"

  local built
  built=$(find "${HOME}/.local/bin" -maxdepth 1 -name "simplex-chat" -type f -executable 2>/dev/null | head -1)
  if [[ -n "$built" ]]; then
    ok "تم بناء simplex-chat من المصدر (stack)."
    return 0
  fi
  die "لم يتم العثور على الثنائي بعد البناء المباشر."
}

download_simplex() {
  if has simplex-chat; then
    if simplex-chat -v >/dev/null 2>&1; then
      ok "simplex-chat جاهز: $(simplex-chat -v 2>/dev/null | head -1)"
      return 0
    else
      warn "الثنائي الموجود لا يعمل (قد يكون غير متوافق). إعادة التثبيت..."
      rm -f "$(command -v simplex-chat)" 2>/dev/null || true
    fi
  fi

  local target="${HOME}/.local/bin/simplex-chat"
  mkdir -p "$(dirname "$target")"

  case "$OS_KIND" in
    macos)
      info "تنزيل simplex-chat لـ macOS (${ARCH_TAG})..."
      local url="https://github.com/simplex-chat/simplex-chat/releases/latest/download/simplex-chat-macos-${ARCH_TAG}"
      curl -fL "$url" -o "${target}.elf" || die "فشل تنزيل simplex-chat من $url"
      chmod 755 "${target}.elf"
      mv "${target}.elf" "$target"
      ok "تم تثبيت simplex-chat."
      return 0
      ;;
    termux)
      info "تنزيل simplex-chat لـ Termux (${ARCH_TAG})..."
      local url="https://github.com/simplex-chat/simplex-chat/releases/latest/download/simplex-chat-ubuntu-22_04-${ARCH_TAG}"
      curl -fL "$url" -o "${target}.elf" || die "فشل تنزيل simplex-chat لـ Termux"
      chmod 755 "${target}.elf"
      local ld_so
      ld_so=$(find "${PREFIX}/glibc/lib" -maxdepth 1 -name 'ld-linux-*.so.*' 2>/dev/null | head -1)
      [[ -z "$ld_so" ]] && die "لم يُعثر على ld-linux داخل ${PREFIX}/glibc/lib"
      cat > "$target" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
unset LD_PRELOAD
exec "${ld_so}" --library-path "${PREFIX}/glibc/lib" "${target}.elf" "\$@"
EOF
      chmod 755 "$target"
      ok "تم تثبيت simplex-chat لـ Termux."
      return 0
      ;;
    linux)
      local glibc_ver
      glibc_ver=$(get_glibc_version)
      info "glibc المكتشف: ${glibc_ver}"

      if glibc_at_least 2 35; then
        info "محاولة تنزيل الثنائي الرسمي لـ Ubuntu 22.04 (${ARCH_TAG})..."
        local url="https://github.com/simplex-chat/simplex-chat/releases/latest/download/simplex-chat-ubuntu-22_04-${ARCH_TAG}"
        if curl -fL "$url" -o "${target}.elf" 2>/dev/null; then
          chmod 755 "${target}.elf"
          if "${target}.elf" -v >/dev/null 2>&1; then
            mv "${target}.elf" "$target"
            ok "تم التثبيت (متوافق)."
            return 0
          else
            warn "الثنائي الحديث لا يعمل على هذا النظام (GLIBC غير كافٍ)."
            rm -f "${target}.elf"
          fi
        fi
      fi

      info "محاولة ثنائي أقدم (v5.4.3) متوافق مع glibc 2.31..."
      local old_arch="$ARCH_TAG"
      [[ "$ARCH_TAG" == "x86_64" ]] && old_arch="x86-64"
      local old_url="https://github.com/simplex-chat/simplex-chat/releases/download/v5.4.3/simplex-chat-ubuntu-20_04-${old_arch}"
      if curl -fL "$old_url" -o "${target}.elf" 2>/dev/null; then
        chmod 755 "${target}.elf"
        if "${target}.elf" -v >/dev/null 2>&1; then
          mv "${target}.elf" "$target"
          ok "تم التثبيت باستخدام الإصدار المتوافق v5.4.3."
          return 0
        else
          rm -f "${target}.elf"
        fi
      fi

      warn "لا يوجد ثنائي جاهز متوافق مع glibc ${glibc_ver}. سيتم البناء من المصدر."
      build_simplex_from_source
      return 0
      ;;
  esac
}

wait_port() {
  local dl=$((SECONDS + 30))
  while (( SECONDS < dl )); do
    if (echo > "/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then return 0; fi
    sleep 0.3
  done
  return 1
}

stop_existing() {
  info "إيقاف أي نسخة سابقة من الوكيل أو المحرك..."
  local agent_pid_file="${APP_HOME}/agent.pid"
  local daemon_pid_file="${APP_HOME}/daemon.pid"
  local pid_val

  if [[ -f "$agent_pid_file" ]]; then
    pid_val=$(cat "$agent_pid_file" 2>/dev/null || true)
    if [[ -n "$pid_val" ]] && kill -0 "$pid_val" 2>/dev/null; then
      kill -TERM "$pid_val" 2>/dev/null || true
      local w=0
      while (( w < 10 )) && kill -0 "$pid_val" 2>/dev/null; do
        sleep 0.3
        ((w++))
      done
      kill -9 "$pid_val" 2>/dev/null || true
    fi
    rm -f "$agent_pid_file"
  fi

  if [[ -f "$daemon_pid_file" ]]; then
    pid_val=$(cat "$daemon_pid_file" 2>/dev/null || true)
    if [[ -n "$pid_val" ]] && kill -0 "$pid_val" 2>/dev/null; then
      kill "$pid_val" 2>/dev/null || true
      sleep 0.3
      kill -9 "$pid_val" 2>/dev/null || true
    fi
    rm -f "$daemon_pid_file"
  fi

  if [[ -d /proc ]]; then
    local pid_num cmdline
    for pid in /proc/[0-9]*; do
      [[ -d "$pid" ]] || continue
      pid_num=${pid#/proc/}
      cmdline=$(tr '\0' ' ' < "$pid/cmdline" 2>/dev/null) || continue
      case "$cmdline" in
        *simplex-chat*"-p $PORT"*) kill "$pid_num" 2>/dev/null || true ;;
        *simplex_agent.py*"$PORT"*) kill "$pid_num" 2>/dev/null || true ;;
      esac
    done
  fi
  sleep 0.5
}

# ==================== تطبيق استعادة قواعد البيانات بأمان بعد إيقاف المحرك ====================
apply_pending_db_restore() {
  local staged_dir="${BACKUP_DIR}/pending_db_restore"
  [[ -d "$staged_dir" ]] || return 0
  info "تطبيق استعادة قواعد البيانات المؤجلة بأمان..."
  for suffix in "_chat.db" "_agent.db"; do
    if [[ -f "${staged_dir}/db${suffix}" ]]; then
      cp -f "${staged_dir}/db${suffix}" "${DB_DIR}${suffix}"
      rm -f "${DB_DIR}${suffix}-wal" "${DB_DIR}${suffix}-shm" 2>/dev/null || true
    fi
  done
  rm -rf "$staged_dir"
  ok "تمت استعادة قواعد البيانات بأمان تام."
}

# ==================== استخراج رابط المرة الواحدة فقط ====================
extract_one_time_link() {
python3 - "$PORT" "$CONFIG_FILE" "$STATE_FILE" "$DEFAULT_BOT_NAME" <<'BOOT_PY'
import base64, json, os, socket, struct, sys, time

PORT = int(sys.argv[1])
CONFIG_FILE = sys.argv[2]
STATE_FILE = sys.argv[3]
DEFAULT_BOT_NAME = sys.argv[4]

def log(m): print(f"[BOOT] {m}", file=sys.stderr, flush=True)

def load_json(path):
    if os.path.isfile(path):
        try:
            with open(path, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            pass
    return {}

class WS:
    def __init__(self, host, port, timeout=10):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        req = (f"GET / HTTP/1.1\r\nHost: {host}:{port}\r\n"
               f"Upgrade: websocket\r\nConnection: Upgrade\r\n"
               f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode()
        self.sock.sendall(req)
        buf = b""
        while b"\r\n\r\n" not in buf:
            c = self.sock.recv(4096)
            if not c: raise RuntimeError("closed")
            buf += c
        self.extra = buf[buf.index(b"\r\n\r\n")+4:]
    def _read(self, n):
        chunks = []
        if self.extra:
            t = self.extra[:n]; chunks.append(t); self.extra = self.extra[len(t):]; n -= len(t)
        while n > 0:
            c = self.sock.recv(n)
            if not c: raise EOFError()
            chunks.append(c); n -= len(c)
        return b"".join(chunks)
    def send(self, obj):
        p = json.dumps(obj, ensure_ascii=False).encode()
        m = os.urandom(4)
        h = bytearray([0x81]); ln = len(p)
        if ln < 126: h.append(0x80 | ln)
        elif ln < 65536: h.append(0x80 | 126); h.extend(struct.pack("!H", ln))
        else: h.append(0x80 | 127); h.extend(struct.pack("!Q", ln))
        h.extend(m)
        self.sock.sendall(bytes(h) + bytes(b ^ m[i%4] for i,b in enumerate(p)))
    def recv(self, timeout=10):
        self.sock.settimeout(timeout)
        chunks = []
        while True:
            b1,b2 = self._read(2)
            fin = b1 & 0x80; op = b1 & 0x0F; ln = b2 & 0x7F
            if ln == 126: ln = struct.unpack("!H", self._read(2))[0]
            elif ln == 127: ln = struct.unpack("!Q", self._read(8))[0]
            m = self._read(4) if (b2 & 0x80) else None
            p = self._read(ln)
            if m: p = bytes(b ^ m[i%4] for i,b in enumerate(p))
            if op == 0x8: raise EOFError()
            if op in (0x9, 0xA): continue
            chunks.append(p)
            if fin: return json.loads(b"".join(chunks).decode())

def find_one_time_link(obj):
    link = ""
    def walk(x):
        nonlocal link
        if isinstance(x, dict):
            for k in ("connFullLink", "connLink", "invitationLink", "connReqContact"):
                v = x.get(k)
                if isinstance(v, str) and v.strip():
                    link = link or v.strip()
            for v in x.values():
                walk(v)
        elif isinstance(x, list):
            for v in x: walk(v)
        elif isinstance(x, str):
            s = x.strip()
            if s.startswith("simplex:") or "simplex.chat/contact#" in s or "simplex.chat/invitation#" in s:
                link = link or s
    walk(obj)
    return link

def main():
    cfg = load_json(CONFIG_FILE)
    st = load_json(STATE_FILE)
    bot_name = cfg.get("bot_name") or DEFAULT_BOT_NAME

    ws = None
    for _ in range(30):
        try: ws = WS("127.0.0.1", PORT); break
        except Exception: time.sleep(0.4)
    if not ws:
        log("FAIL: WebSocket"); return 3

    corr = [0]
    def cmd(c, t=20):
        corr[0] += 1; cid = str(corr[0])
        ws.send({"corrId": cid, "cmd": c})
        dl = time.time() + t
        while time.time() < dl:
            try: r = ws.recv(timeout=2)
            except socket.timeout: continue
            if r.get("corrId") == cid: return r.get("resp", {})
        return {"type": "timeout"}

    u = cmd("/user")
    if u.get("type") != "activeUser":
        log("FAIL: /user"); return 1
    uid = u["user"]["userId"]
    prof = dict(u["user"].get("profile") or {})
    changed = False
    if prof.get("displayName") != bot_name:
        prof["displayName"] = bot_name
        changed = True
    if cfg.get("bot_bio") and prof.get("fullName") != cfg.get("bot_bio"):
        prof["fullName"] = cfg.get("bot_bio")
        changed = True
    if cfg.get("bot_avatar") and prof.get("image") != cfg.get("bot_avatar"):
        prof["image"] = cfg.get("bot_avatar")
        changed = True
    if changed:
        cmd(f"/_profile {uid} {json.dumps(prof, ensure_ascii=False)}")

    if st.get("owner_contact_id") is not None:
        cmd(f"/_delete_address {uid}")
        print("LOCKED:1")
        return 0

    cmd(f"/_address_settings {uid} {json.dumps({'businessAddress': False, 'autoAccept': {'acceptIncognito': False}})}")
    cmd(f"/_delete_address {uid}")

    conn_res = cmd(f"/_connect {uid}")
    link = find_one_time_link(conn_res)
    if link:
        print(f"ONETIME:{link}")
        print("MODE:connect")
        return 0

    addr_res = cmd(f"/_address {uid}")
    link = find_one_time_link(addr_res)
    if link:
        print(f"ONETIME:{link}")
        print("MODE:auto_delete_address")
        return 0

    log(f"FAIL: no one-time link ({conn_res} / {addr_res})")
    return 2

sys.exit(main())
BOOT_PY
}

# ==================== كتابة وكيل الذكاء الاصطناعي (مع الحفاظ على التطوير الذاتي) ====================
write_agent_code() {
  local force_rewrite="${1:-0}"
  mkdir -p "$APP_HOME" "$BACKUP_DIR" "$SKILLS_DIR"
  local agent_file="${APP_HOME}/simplex_agent.py"
  local self_improved_flag="${APP_HOME}/.self_improved"

  if [[ "$force_rewrite" != "1" && -f "$agent_file" && -f "$self_improved_flag" ]]; then
    if [[ "$SCRIPT_PATH" -nt "$self_improved_flag" ]]; then
      info "تم رصد نسخة أحدث من SimpleXAgent.sh — جارٍ تحديث كود الوكيل تلقائياً..."
      rm -f "$self_improved_flag"
    else
      ok "تم الاحتفاظ بنسخة الوكيل المطوّرة ذاتياً (لإعادة التعيين استخدم: $0 reset-code أو /restoresys)."
      return 0
    fi
  fi

  cat > "$agent_file" <<'AGENT_PY'
import ast
import base64
import collections
import concurrent.futures
import difflib
import xml.etree.ElementTree as ET
import glob
import hashlib
import html as html_mod
import io
import json
import os
import platform
import py_compile
import queue
import random
import re
import shlex
import shutil
import signal
import socket
import ssl
import struct
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile

PORT = int(sys.argv[1])
FILES_DIR = sys.argv[2]
APP_HOME = sys.argv[3]
DB_DIR = sys.argv[4]
SCRIPT_PATH = sys.argv[5]
DEFAULT_BOT_NAME = sys.argv[6]

CONFIG_FILE = os.path.join(APP_HOME, "agent_config.json")
STATE_FILE = os.path.join(APP_HOME, "agent_state.json")
HIST_FILE = os.path.join(APP_HOME, "chat_histories.json")
MEMORY_FILE = os.path.join(APP_HOME, "user_memory.json")
USER_PROFILE_FILE = os.path.join(APP_HOME, "user_profile.json")
USAGE_FILE = os.path.join(APP_HOME, "usage_stats.json")
BACKUP_DIR = os.path.join(APP_HOME, "backups")
SKILLS_DIR = os.path.join(APP_HOME, "skills")
PROJECTS_DIR = os.path.join(APP_HOME, "projects")
PROJECTS_INDEX_FILE = os.path.join(PROJECTS_DIR, "projects_index.json")
SYSTEM_BACKUP = os.path.join(BACKUP_DIR, "system_backup.tar.gz")
STAGED_DB_DIR = os.path.join(BACKUP_DIR, "pending_db_restore")
PENDING_RESTART_FILE = os.path.join(APP_HOME, "pending_restart_notify.json")
SELF_IMPROVED_FLAG = os.path.join(APP_HOME, ".self_improved")
BRIDGES_DIR = os.path.join(APP_HOME, "bridges")
TOOLCHAINS_DIR = os.path.join(APP_HOME, "toolchains")
WA_BRIDGE_PORT = int(os.environ.get("SIMPLEX_WA_PORT", "5231"))
TG_BRIDGE_PORT = int(os.environ.get("SIMPLEX_TG_PORT", "5232"))

# ==================== إعدادات الذكاء الاصطناعي الاحتياطي (Ai H) ====================
OAI_BASE = base64.b64decode("aHR0cHM6Ly9vYWkuYWlob3JkZS5uZXQvdjE=").decode()
AI_API = base64.b64decode("aHR0cHM6Ly9haWhvcmRlLm5ldC9hcGk=").decode()
MAX_IMAGE_BYTES = int(3.5 * 1024 * 1024)
AVATAR_MAX_BYTES = 180 * 1024
MODEL_CACHE_SEC = 60.0
GEMMA4_PATTERN = re.compile(r"gemma[\s_-]?4", re.I)
IMAGE_EXTS = {".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp"}
VIDEO_EXTS = {".mp4", ".mov", ".mkv", ".webm", ".avi", ".m4v"}
AUDIO_EXTS = {".ogg", ".oga", ".opus", ".mp3", ".wav", ".m4a", ".aac", ".flac"}
TEXT_EXTS = {
    ".txt", ".md", ".py", ".js", ".ts", ".jsx", ".tsx", ".html", ".htm", ".css",
    ".json", ".yaml", ".yml", ".toml", ".ini", ".cfg", ".conf", ".sh", ".bash",
    ".zsh", ".c", ".cpp", ".cc", ".h", ".hpp", ".java", ".go", ".rs", ".php",
    ".rb", ".sql", ".xml", ".csv", ".tsv", ".log", ".env", ".gitignore", ".dockerfile",
}
BROWSER_UA = "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36"

STREAM_EDIT_INTERVAL = 0.85
MAX_MSG_CHARS = 6500
MAX_HISTORY_MSGS = 20
MAX_TOOL_STEPS = 48
MAX_TOOL_STEPS_GENERAL = 16
STALL_LIMIT = 4
CONFIRM_TTL_SEC = 600
SUMMARY_MAX_CHARS = 1800
CONFIRM_FILE = os.path.join(APP_HOME, "pending_confirmations.json")

try:
    from PIL import Image as PILImage
except Exception:
    PILImage = None

SSL_CTX = ssl.create_default_context()

def log(m):
    t = time.strftime("%H:%M:%S")
    print(f"[AGENT {t}] {m}", flush=True)

# ==================== إدارة الإعدادات، الذاكرة، والإحصائيات ====================
config_lock = threading.Lock()
state_file_lock = threading.Lock()
history_lock = threading.Lock()
memory_lock = threading.Lock()
usage_lock = threading.Lock()

DEFAULT_CONFIG = {
    "bot_name": DEFAULT_BOT_NAME,
    "bot_bio": "✨ وكيلك الذكي الشخصي المتكيف",
    "bot_avatar": "",
    "personality": "joyful",
    "role_mode": "auto",  # auto | dev | designer | marketer | general
    "custom_system_prompt": "",
    "active_provider": None,
    "saved_providers": [],
    "voice": {
        "stt_provider": "auto",      # auto | gemini | groq | openai | custom | off
        "stt_api_key": "",
        "stt_endpoint": "",
        "stt_model": "",
        "stt_headers": {},
        "tts_provider": "edge",      # edge | openai | off
        "tts_voice": "ar-SA-HamedNeural",
        "tts_reply_mode": "auto",    # auto | always | never
    },
}

def atomic_write_json(path, data, mode=0o600):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.{threading.get_ident()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    try:
        os.chmod(tmp, mode)
    except Exception:
        pass
    os.replace(tmp, path)

def load_config():
    with config_lock:
        cfg = dict(DEFAULT_CONFIG)
        if os.path.isfile(CONFIG_FILE):
            try:
                with open(CONFIG_FILE, "r", encoding="utf-8") as f:
                    data = json.load(f)
                if isinstance(data, dict):
                    cfg.update(data)
            except Exception as e:
                log(f"⚠️ خطأ قراءة الإعدادات: {e}")
        return cfg

def save_config(cfg):
    with config_lock:
        atomic_write_json(CONFIG_FILE, cfg, mode=0o600)

def load_agent_state():
    with state_file_lock:
        if os.path.isfile(STATE_FILE):
            try:
                with open(STATE_FILE, "r", encoding="utf-8") as f:
                    return json.load(f)
            except Exception:
                pass
        return {"owner_contact_id": None, "address_deleted": False}

def save_agent_state(st):
    with state_file_lock:
        atomic_write_json(STATE_FILE, st, mode=0o600)

def load_user_memory():
    with memory_lock:
        if os.path.isfile(MEMORY_FILE):
            try:
                with open(MEMORY_FILE, "r", encoding="utf-8") as f:
                    d = json.load(f)
                if isinstance(d, dict):
                    return d
            except Exception:
                pass
        return {"facts": [], "prefs": {}}

def save_user_memory(mem):
    with memory_lock:
        atomic_write_json(MEMORY_FILE, mem, mode=0o600)

def add_memory_fact(fact_text):
    t = (fact_text or "").strip()
    if not t:
        return
    mem = load_user_memory()
    facts = [x for x in (mem.get("facts") or []) if x != t]
    facts.append(t)
    mem["facts"] = facts[-30:]
    save_user_memory(mem)

# ==================== ملف متطلبات وأسلوب المستخدم الدائم (User Profile) ====================
user_profile_lock = threading.Lock()
projects_lock = threading.Lock()

DEFAULT_USER_PROFILE = {
    "profession": "",
    "reply_style": "",
    "language": "",
    "preferred_stack": [],
    "rules": [],
}

def load_user_profile():
    with user_profile_lock:
        prof = dict(DEFAULT_USER_PROFILE)
        if os.path.isfile(USER_PROFILE_FILE):
            try:
                with open(USER_PROFILE_FILE, "r", encoding="utf-8") as f:
                    d = json.load(f)
                if isinstance(d, dict):
                    prof.update(d)
            except Exception:
                pass
        return prof

def save_user_profile(prof):
    with user_profile_lock:
        atomic_write_json(USER_PROFILE_FILE, prof, mode=0o600)

def format_user_profile_prompt(prof):
    lines = []
    if prof.get("profession"):
        lines.append(f"• تخصص/خلفية المستخدم: {prof['profession']}")
    if prof.get("reply_style"):
        lines.append(f"• أسلوب الرد المطلوب دائماً: {prof['reply_style']}")
    if prof.get("language"):
        lines.append(f"• اللغة المفضلة: {prof['language']}")
    if prof.get("preferred_stack"):
        lines.append(f"• التقنيات المفضلة: {', '.join(prof['preferred_stack'])}")
    if prof.get("rules"):
        lines.append("• قواعد دائمة يجب الالتزام بها في كل رد:")
        for r in prof["rules"][-15:]:
            lines.append(f"  - {r}")
    return "\n".join(lines)

# ==================== إدارة المشاريع المنظمة وخريطة التنفيذ (Execution Map) ====================
def _load_projects_index():
    os.makedirs(PROJECTS_DIR, exist_ok=True)
    if os.path.isfile(PROJECTS_INDEX_FILE):
        try:
            with open(PROJECTS_INDEX_FILE, "r", encoding="utf-8") as f:
                d = json.load(f)
            if isinstance(d, dict):
                return d
        except Exception:
            pass
    return {"seq": 0, "projects": {}, "active_by_target": {}}

def _save_projects_index(idx):
    os.makedirs(PROJECTS_DIR, exist_ok=True)
    atomic_write_json(PROJECTS_INDEX_FILE, idx, mode=0o600)

def _slugify_project(name):
    s = re.sub(r"[^a-zA-Z0-9_-]+", "_", (name or "project").strip()).strip("_").lower()
    return (s[:28] if s else "project")

def _sync_project_markdown(proj_dir, pmap):
    md_path = os.path.join(proj_dir, "PROJECT_MAP.md")
    lines = [
        f"# {pmap.get('name')} (`{pmap.get('id')}`)",
        f"- **الحالة:** {pmap.get('status', 'in_progress')}",
        f"- **التقنيات:** {', '.join(pmap.get('tech_stack') or []) or 'غير محددة'}",
        f"- **آخر نقطة توقف:** {pmap.get('last_checkpoint') or 'لا يوجد'}",
        f"- **آخر تحديث:** {pmap.get('updated_at', '')}",
        "",
        "## خريطة التنفيذ (Steps)",
    ]
    for st in (pmap.get("steps") or []):
        mark = "x" if st.get("status") == "done" else ("/" if st.get("status") == "in_progress" else " ")
        note = f" — _{st['note']}_" if st.get("note") else ""
        lines.append(f"- [{mark}] #{st.get('id')}: {st.get('title')}{note}")
    if pmap.get("files"):
        lines.append("")
        lines.append("## الملفات المنشأة/المعدلة")
        for fn in pmap["files"][-50:]:
            lines.append(f"- `{fn}`")
    try:
        with open(md_path, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
    except Exception:
        pass

def _save_project_map(proj_dir, pmap):
    pmap["updated_at"] = time.strftime("%Y-%m-%d %H:%M:%S")
    map_path = os.path.join(proj_dir, "execution_map.json")
    atomic_write_json(map_path, pmap, mode=0o600)
    _sync_project_markdown(proj_dir, pmap)

def get_active_project_for_target(target):
    if not target:
        return None
    tkey = f"{target[0]}:{target[1]}"
    with projects_lock:
        idx = _load_projects_index()
        pid = (idx.get("active_by_target") or {}).get(tkey)
        if not pid:
            return None
        meta = (idx.get("projects") or {}).get(pid)
        if not meta or not os.path.isdir(meta.get("dir", "")):
            return None
        map_path = os.path.join(meta["dir"], "execution_map.json")
        if os.path.isfile(map_path):
            try:
                with open(map_path, "r", encoding="utf-8") as f:
                    return json.load(f)
            except Exception:
                pass
        return meta

def register_file_in_active_project(abs_file_path):
    ap = os.path.abspath(abs_file_path)
    cur = os.path.dirname(ap)
    for _ in range(5):
        map_path = os.path.join(cur, "execution_map.json")
        if os.path.isfile(map_path):
            with projects_lock:
                try:
                    with open(map_path, "r", encoding="utf-8") as f:
                        pmap = json.load(f)
                    rel = os.path.relpath(ap, cur)
                    files = pmap.setdefault("files", [])
                    if rel not in files:
                        files.append(rel)
                    _save_project_map(cur, pmap)
                except Exception:
                    pass
            return
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent

def handle_project_manager_tool(args, target=None):
    act = (args.get("action") or "list").strip().lower()
    tkey = f"{target[0]}:{target[1]}" if target else ""
    with projects_lock:
        idx = _load_projects_index()

        if act == "create":
            name = str(args.get("name") or "New Project").strip()
            idx["seq"] = int(idx.get("seq") or 0) + 1
            pid = f"p{idx['seq']:03d}"
            slug = _slugify_project(args.get("slug") or name)
            pdir = os.path.join(PROJECTS_DIR, f"{pid}_{slug}")
            os.makedirs(pdir, exist_ok=True)
            raw_steps = args.get("steps") or []
            steps = []
            for i, s in enumerate(raw_steps, 1):
                if isinstance(s, dict):
                    steps.append({"id": i, "title": str(s.get("title") or s), "status": s.get("status", "pending"), "note": str(s.get("note", ""))})
                else:
                    steps.append({"id": i, "title": str(s), "status": "pending", "note": ""})
            pmap = {
                "id": pid,
                "name": name,
                "slug": slug,
                "dir": pdir,
                "status": "in_progress",
                "tech_stack": args.get("tech_stack") if isinstance(args.get("tech_stack"), list) else [],
                "created_at": time.strftime("%Y-%m-%d %H:%M:%S"),
                "updated_at": time.strftime("%Y-%m-%d %H:%M:%S"),
                "steps": steps,
                "files": [],
                "last_checkpoint": str(args.get("checkpoint") or "تم إنشاء المشروع وتهيئة خريطة التنفيذ"),
            }
            _save_project_map(pdir, pmap)
            idx.setdefault("projects", {})[pid] = {"id": pid, "name": name, "dir": pdir, "status": "in_progress"}
            if tkey:
                idx.setdefault("active_by_target", {})[tkey] = pid
                chat_cwds[target] = pdir
            _save_projects_index(idx)
            return json.dumps({"ok": True, "project_id": pid, "dir": pdir, "map": pmap}, ensure_ascii=False, indent=2)

        if act == "list":
            projs = list((idx.get("projects") or {}).values())
            if not projs:
                return "لا توجد مشاريع مسجلة في خريطة المشاريع بعد."
            out = []
            for meta in projs:
                mp = os.path.join(meta.get("dir", ""), "execution_map.json")
                if os.path.isfile(mp):
                    try:
                        with open(mp, "r", encoding="utf-8") as f:
                            pm = json.load(f)
                        done_c = sum(1 for s in (pm.get("steps") or []) if s.get("status") == "done")
                        tot_c = len(pm.get("steps") or [])
                        out.append(f"• `{pm['id']}` — **{pm['name']}** [{pm.get('status')}] ({done_c}/{tot_c} خطوات) | `{pm['dir']}`\n  آخر توقف: {pm.get('last_checkpoint', '-')}")
                        continue
                    except Exception:
                        pass
                out.append(f"• `{meta['id']}` — **{meta['name']}** | `{meta['dir']}`")
            return "\n".join(out)

        pid = str(args.get("project_id") or "").strip().lower()
        if not pid and tkey:
            pid = (idx.get("active_by_target") or {}).get(tkey, "")
        meta = (idx.get("projects") or {}).get(pid)
        if not meta or not os.path.isdir(meta.get("dir", "")):
            return f"⚠️ لم يتم العثور على المشروع `{pid or 'النشط'}`. استخدم `list` لعرض المشاريع."
        pdir = meta["dir"]
        mp = os.path.join(pdir, "execution_map.json")
        with open(mp, "r", encoding="utf-8") as f:
            pmap = json.load(f)

        if act == "open":
            if tkey:
                idx.setdefault("active_by_target", {})[tkey] = pid
                chat_cwds[target] = pdir
                _save_projects_index(idx)
            return json.dumps({"ok": True, "active_project": pid, "dir": pdir, "map": pmap}, ensure_ascii=False, indent=2)

        if act == "get_map":
            return json.dumps(pmap, ensure_ascii=False, indent=2)

        if act == "update_step":
            step_id = args.get("step_id")
            new_st = str(args.get("status") or "done").strip().lower()
            note = str(args.get("note") or "").strip()
            found = False
            for st in (pmap.get("steps") or []):
                if str(st.get("id")) == str(step_id) or (args.get("step_title") and args.get("step_title") in st.get("title", "")):
                    st["status"] = new_st
                    if note:
                        st["note"] = note
                    found = True
                    break
            if not found and args.get("step_title"):
                nid = len(pmap.get("steps") or []) + 1
                pmap.setdefault("steps", []).append({"id": nid, "title": str(args["step_title"]), "status": new_st, "note": note})
            if args.get("checkpoint"):
                pmap["last_checkpoint"] = str(args["checkpoint"])
            if all(s.get("status") == "done" for s in (pmap.get("steps") or [])) and pmap.get("steps"):
                pmap["status"] = "completed"
                meta["status"] = "completed"
                _save_projects_index(idx)
            _save_project_map(pdir, pmap)
            return json.dumps({"ok": True, "map": pmap}, ensure_ascii=False, indent=2)

        if act == "set_checkpoint":
            pmap["last_checkpoint"] = str(args.get("checkpoint") or "")
            if args.get("status"):
                pmap["status"] = str(args["status"])
                meta["status"] = pmap["status"]
                _save_projects_index(idx)
            _save_project_map(pdir, pmap)
            return f"✅ تم حفظ نقطة التوقف للمشروع `{pid}`: {pmap['last_checkpoint']}"

    return "إجراء project_manager غير معروف."


def record_usage(provider_name, latency_ms, input_chars=0, output_chars=0, ok=True):
    with usage_lock:
        stats = {}
        if os.path.isfile(USAGE_FILE):
            try:
                with open(USAGE_FILE, "r", encoding="utf-8") as f:
                    stats = json.load(f)
            except Exception:
                stats = {}
        p = stats.setdefault(provider_name or "unknown", {"calls": 0, "errors": 0, "total_ms": 0, "in_chars": 0, "out_chars": 0})
        p["calls"] += 1
        if not ok:
            p["errors"] += 1
        p["total_ms"] += int(latency_ms)
        p["in_chars"] += int(input_chars)
        p["out_chars"] += int(output_chars)
        try:
            atomic_write_json(USAGE_FILE, stats, mode=0o600)
        except Exception:
            pass

# ==================== نظام الأدوار المتكيف والصلاحيات الذكية ====================
ROLE_PROFILES = {
    "dev": {
        "label": "👨‍💻 مهندس برمجيات ومطور (صلاحيات عليا)",
        "shell_timeout": 120,
        "allow_pkg_install": True,
        "allow_bg_jobs": True,
        "tools": ["system_info", "list_dir", "grep_search", "read_file", "edit_file", "write_file", "run_shell", "start_bg_job", "job_status", "stop_job", "web_search", "web_fetch", "send_file", "send_voice", "social_bridge", "apk_toolchain", "project_manager", "update_user_profile"],
        "prompt": (
            "الدور النشط: مهندس برمجيات ومطور أول (Senior Software & Systems Engineer).\n"
            "• لديك صلاحيات تطوير عليا: تثبيت الحزم والمكتبات (`pip`, `npm`, `cargo`, `apt`)، بناء التطبيقات، تشغيل الخوادم في الخلفية عبر `start_bg_job`، وكتابة الاختبارات وتشغيلها.\n"
            "• القاعدة الذهبية للمبرمجين: قبل تعديل أي ملف موجود، اقرأه أو ابحث فيه (`grep_search` / `read_file`) واستخدم `edit_file` للتعديل الجراحي الدقيق بدلاً من إعادة كتابة الملف كاملاً. وبعد كتابة أو تعديل أي كود، اختبره فعلياً (`py_compile`, `pytest`, `node --check`, `npm test`, إلخ) وتأكد من نجاحه قبل تسليم النتيجة.\n"
            "• نظّم المشاريع داخل مجلد المشاريع أو المسار الحالي بدقة.\n"
            "• لبناء تطبيقات أندرويد (APK): افحص البيئة أولاً عبر `apk_toolchain(action=\"check_env\")`. "
            "اختر دائماً أخف مسار متوافق مع جهاز المستخدم (المسار المباشر `aapt2 + javac + d8/dx + apksigner` لتطبيقات Java/XML السريعة، أو Gradle CLI عند الحاجة لـ Kotlin/مكتبات)، ثم وقّع الـ APK وأرسله للمستخدم بالصيغة المطلوبة (`.apk` أو `.zip`) عبر `send_file`."
        ),
    },
    "designer": {
        "label": "🎨 مصمم UI/UX وهوية بصرية",
        "shell_timeout": 45,
        "allow_pkg_install": False,
        "allow_bg_jobs": False,
        "tools": ["list_dir", "read_file", "edit_file", "write_file", "run_shell", "web_search", "web_fetch", "send_file", "send_voice", "project_manager", "update_user_profile"],
        "prompt": (
            "الدور النشط: مصمم واجهات وتجربة مستخدم وهوية بصرية (UI/UX & Brand Designer).\n"
            "• ركّز على الجماليات، التباين اللوني، الخطوط، التجاوب (Responsive HTML/CSS/SVG)، وتوليد نماذج أولية أو معالجة الصور وإرسالها للمستخدم عبر `send_file`.\n"
            "• التزم بصلاحيات إنشاء وتعديل ملفات التصميم والوسائط فقط دون المساس بإعدادات النظام."
        ),
    },
    "marketer": {
        "label": "📈 خبير تسويق رقمي ومحتوى",
        "shell_timeout": 30,
        "allow_pkg_install": False,
        "allow_bg_jobs": False,
        "tools": ["web_search", "web_fetch", "read_file", "write_file", "edit_file", "send_file", "send_voice", "social_bridge", "project_manager", "update_user_profile"],
        "prompt": (
            "الدور النشط: استراتيجي تسويق رقمي وصانع محتوى وتحليل أسواق (Growth & Marketing Strategist).\n"
            "• ركّز على البحث في السوق (`web_search`)، صياغة نصوص إعلانية مقنعة، خطط إطلاق، SEO، وتقارير منظمة بصيغة Markdown أو CSV.\n"
            "• صلاحياتك محصورة في البحث وإنشاء مستندات وتقارير المحتوى وإرسالها."
        ),
    },
    "general": {
        "label": "💬 محادثة",
        "shell_timeout": 35,
        "allow_pkg_install": False,
        "allow_bg_jobs": False,
        "tools": ["system_info", "list_dir", "read_file", "write_file", "run_shell", "web_search", "web_fetch", "send_file", "send_voice", "social_bridge", "apk_toolchain", "project_manager", "update_user_profile"],
        "prompt": (
            "تحدّث بعفوية ودفء كإنسان حقيقي وصديق قريب.\n"
            "• في التحيات والأسئلة البسيطة رد باختصار وود طبيعي بدون قوائم خدمات أو تعريفات آلية."
        ),
    },
}

DEV_KEYWORDS_RE = re.compile(
    r"(?:\b(?:app|api|backend|frontend|react|next\.?js|vue|flutter|python|node|npm|pip|git|docker|bash|script|code|bug|debug|test|pytest|build|compile|server|database|sql|sqlite|linux|deploy|cli|bot|agent|json|html|js|ts|css|rust|go|java|php)\b|"
    r"برمج|كود|تطبيق|موقع|سيرفر|خادم|أداة|سكربت|قاعدة بيانات|واجهة برمجية|اختبار|تثبيت|مكتبة|حزمة|بايثون|جافاسكربت|تطوير|خطأ برمجي|ثغرة|مشروع)",
    re.I,
)
DESIGNER_KEYWORDS_RE = re.compile(
    r"(?:\b(?:ui|ux|figma|logo|brand|palette|typography|mockup|wireframe|svg|illustrator|photoshop|banner|poster|avatar|gradient)\b|"
    r"تصميم|مصمم|شعار|لوجو|هوية بصرية|ألوان|لوحة ألوان|واجهة مستخدم|تجربة مستخدم|بوستر|بنر|أيقونة|تعديل صورة|ضغط صورة)",
    re.I,
)
MARKETER_KEYWORDS_RE = re.compile(
    r"(?:\b(?:seo|marketing|campaign|funnel|copywriting|ctr|roi|ads|landing page|social media|audience|pitch)\b|"
    r"تسويق|مسوق|حملة|إعلان|محتوى|منشور|مبيعات|عملاء|استراتيجية|تحليل منافسين|سيو|خطة إطلاق)",
    re.I,
)

def detect_intent_and_role(text, cfg, has_media=False, has_file=False, file_name=""):
    mode = (cfg.get("role_mode") or "auto").lower()
    if mode in ROLE_PROFILES:
        role = mode
    else:
        t = f"{text or ''} {file_name or ''}"
        if has_file and os.path.splitext(file_name.lower())[1] in {".py", ".js", ".ts", ".jsx", ".tsx", ".sh", ".go", ".rs", ".java", ".c", ".cpp", ".json", ".sql", ".html", ".css"}:
            role = "dev"
        elif DEV_KEYWORDS_RE.search(t):
            role = "dev"
        elif DESIGNER_KEYWORDS_RE.search(t) or (has_media and not DEV_KEYWORDS_RE.search(t)):
            role = "designer"
        elif MARKETER_KEYWORDS_RE.search(t):
            role = "marketer"
        else:
            role = "general"
    return role

# ==================== المهارات المخصصة الخفيفة (User Skills) ====================
def load_custom_skills():
    skills = []
    if not os.path.isdir(SKILLS_DIR):
        return skills
    for fn in sorted(os.listdir(SKILLS_DIR)):
        if fn.endswith((".md", ".txt", ".json")):
            fp = os.path.join(SKILLS_DIR, fn)
            try:
                with open(fp, "r", encoding="utf-8") as f:
                    content = f.read(3000).strip()
                if content:
                    skills.append({"name": os.path.splitext(fn)[0], "file": fn, "content": content})
            except Exception:
                pass
    return skills

# ==================== الشخصية ونظام الأدوات الذكي ====================
PERSONALITIES = {
    "joyful": "أنت صديق ومساعد شخصي تتحدث بأسلوب إنساني دافئ وطبيعي وعفوي، وترد بقدر السؤال بدون تكلف أو ردود روبوتية.",
    "pro": "أنت زميل عمل خبير ومحترف، إجاباتك مركزة وعملية وواضحة بأسلوب إنساني مباشر.",
    "tech": "أنت مهندس تقني ذكي وودود تشرح ببساطة واختصار مع أمثلة عملية مباشرة.",
}

TOOL_DEFS = {
    "system_info": {
        "desc": "معلومات الجهاز والنظام وبيئة التطوير (CPU, RAM, Disk, Python, Node, Git, Docker).",
        "params": {"type": "object", "properties": {}, "required": []},
    },
    "list_dir": {
        "desc": "استعراض ملفات ومجلدات مسار معين بشكل شجري مختصر.",
        "params": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "المسار المطلوب (اختياري، الافتراضي المسار الحالي)"},
                "max_depth": {"type": "integer", "description": "العمق الأقصى (الافتراضي 2)"},
            },
            "required": [],
        },
    },
    "grep_search": {
        "desc": "البحث السريع عن نص أو تعبير نمطي داخل ملفات المشروع.",
        "params": {
            "type": "object",
            "properties": {
                "pattern": {"type": "string", "description": "النص أو Regex المراد البحث عنه"},
                "path": {"type": "string", "description": "المجلد أو الملف (الافتراضي المسار الحالي)"},
            },
            "required": ["pattern"],
        },
    },
    "read_file": {
        "desc": "قراءة أسطر محددة من ملف نصي أو برمجي مع أرقام الأسطر.",
        "params": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "مسار الملف"},
                "start_line": {"type": "integer", "description": "سطر البداية (الافتراضي 1)"},
                "end_line": {"type": "integer", "description": "سطر النهاية (الافتراضي 220)"},
            },
            "required": ["path"],
        },
    },
    "edit_file": {
        "desc": "تعديل جراحي فائق السرعة لملف موجود (يدعم تعديلاً واحداً أو قائمة تعديلات متفرقة `edits` في خطوة واحدة، أو تحديد نطاق أسطر `start_line`/`end_line`).",
        "params": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "مسار الملف"},
                "edits": {
                    "type": "array",
                    "description": "قائمة تعديلات متفرقة في نفس الملف دفعة واحدة: [{search, replace}]",
                    "items": {
                        "type": "object",
                        "properties": {
                            "search": {"type": "string"},
                            "replace": {"type": "string"},
                        },
                        "required": ["search", "replace"],
                    },
                },
                "search": {"type": "string", "description": "النص الأصلي (للتعديل المفرد)"},
                "replace": {"type": "string", "description": "النص الجديد البديل"},
                "start_line": {"type": "integer", "description": "سطر البداية (اختياري للاستبدال بالنطاق)"},
                "end_line": {"type": "integer", "description": "سطر النهاية (اختياري للاستبدال بالنطاق)"},
            },
            "required": ["path"],
        },
    },
    "write_file": {
        "desc": "إنشاء ملف جديد أو كتابة محتواه بالكامل.",
        "params": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "مسار الملف"},
                "content": {"type": "string", "description": "المحتوى الكامل"},
            },
            "required": ["path", "content"],
        },
    },
    "run_shell": {
        "desc": "تنفيذ أمر Shell (المسار الحالي CWD محفوظ تلقائياً عند استخدام cd).",
        "params": {
            "type": "object",
            "properties": {
                "command": {"type": "string", "description": "الأمر المراد تنفيذه"},
            },
            "required": ["command"],
        },
    },
    "start_bg_job": {
        "desc": "تشغيل أمر طويل بالخلفية (مثل خادم ويب، بناء تطبيق، مراقبة) وإرجاع رقم المهمة job_id.",
        "params": {
            "type": "object",
            "properties": {
                "command": {"type": "string", "description": "الأمر المراد تشغيله بالخلفية"},
                "name": {"type": "string", "description": "اسم وصفي للمهمة"},
            },
            "required": ["command"],
        },
    },
    "job_status": {
        "desc": "فحص حالة مهمة خلفية وقراءة آخر مخرجاتها.",
        "params": {
            "type": "object",
            "properties": {
                "job_id": {"type": "string", "description": "معرّف المهمة (أو فارغ لعرض كل المهام)"},
            },
            "required": [],
        },
    },
    "stop_job": {
        "desc": "إيقاف مهمة خلفية قيد التشغيل.",
        "params": {
            "type": "object",
            "properties": {
                "job_id": {"type": "string", "description": "معرّف المهمة"},
            },
            "required": ["job_id"],
        },
    },
    "web_search": {
        "desc": "البحث في الويب عن معلومات حديثة أو وثائق أو حلول برمجية وإرجاع روابط ومقتطفات.",
        "params": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "عبارة البحث"},
                "max_results": {"type": "integer", "description": "عدد النتائج (الافتراضي 5)"},
            },
            "required": ["query"],
        },
    },
    "web_fetch": {
        "desc": "جلب وقراءة النص النظيف لصفحة ويب من رابط مباشر.",
        "params": {
            "type": "object",
            "properties": {
                "url": {"type": "string", "description": "رابط الصفحة يبدأ بـ http/https"},
            },
            "required": ["url"],
        },
    },
    "send_file": {
        "desc": "إرسال ملف أو مستند أو صورة أو فيديو إلى المستخدم في الدردشة.",
        "params": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "مسار الملف"},
                "caption": {"type": "string", "description": "وصف مختصر للملف"},
            },
            "required": ["path"],
        },
    },
    "send_voice": {
        "desc": "توليد رسالة صوتية بصيغة SimpleX الأصلية وإرسالها مع النص تحتها مباشرة. استخدمها عندما يطلب المستخدم الرد بالصوت.",
        "params": {
            "type": "object",
            "properties": {
                "text": {"type": "string", "description": "النص المراد تحويله إلى كلام وإرساله كرسالة صوتية"},
            },
            "required": ["text"],
        },
    },
    "social_bridge": {
        "desc": "إدارة وربط منصات التواصل (WhatsApp Web, Telegram Web, Instagram, Facebook, TikTok, YouTube) عند الطلب فقط (Lazy-loading)، وفحص البيئة، وإرسال/قراءة الرسائل بعد الربط.",
        "params": {
            "type": "object",
            "properties": {
                "platform": {"type": "string", "description": "whatsapp | telegram | instagram | facebook | youtube | tiktok | all"},
                "action": {"type": "string", "description": "env | guide | status | setup | pair_code | qr | send_code | verify_code | verify_2fa | chats | messages | send | logout"},
                "phone": {"type": "string", "description": "رقم الهاتف مع رمز الدولة بدون + (للواتساب/تيليجرام)"},
                "code": {"type": "string", "description": "كود التحقق"},
                "password": {"type": "string", "description": "كلمة مرور التحقق بخطوتين 2FA"},
                "to": {"type": "string", "description": "المستلم (رقم/معرّف/JID/username)"},
                "text": {"type": "string", "description": "نص الرسالة"},
                "media_path": {"type": "string", "description": "مسار ملف مرفق اختياري"},
                "limit": {"type": "integer", "description": "عدد العناصر (الافتراضي 15)"},
                "mode": {"type": "string", "description": "mtproto | web | bot (لتيليجرام)"},
            },
            "required": ["platform", "action"],
        },
    },
    "project_manager": {
        "desc": "إدارة المشاريع المنظمة في مجلد projects/ بمعرّف فريد (ID) وخريطة تنفيذ (execution_map.json) لإكمال أي مشروع لاحقاً عبر المحادثات.",
        "params": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "description": "create | list | open | get_map | update_step | set_checkpoint"},
                "project_id": {"type": "string", "description": "معرف المشروع مثل p001"},
                "name": {"type": "string", "description": "اسم المشروع عند الإنشاء"},
                "slug": {"type": "string", "description": "اسم مختصر إنجليزي للمجلد (اختياري)"},
                "tech_stack": {"type": "array", "items": {"type": "string"}, "description": "التقنيات المستخدمة"},
                "steps": {"type": "array", "items": {"type": "string"}, "description": "خطوات خريطة التنفيذ عند الإنشاء"},
                "step_id": {"type": "integer", "description": "رقم الخطوة للتحديث"},
                "step_title": {"type": "string", "description": "عنوان الخطوة"},
                "status": {"type": "string", "description": "pending | in_progress | done | completed"},
                "note": {"type": "string", "description": "ملاحظة على الخطوة"},
                "checkpoint": {"type": "string", "description": "ملخص آخر نقطة توقف للإكمال لاحقاً"},
            },
            "required": ["action"],
        },
    },
    "update_user_profile": {
        "desc": "تحديث ملف متطلبات وأسلوب المستخدم الدائم (مثل: مبرمج، يفضل رداً مختصراً، تقنيات مفضلة، قواعد دائمة) ليُطبق في كل المحادثات.",
        "params": {
            "type": "object",
            "properties": {
                "profession": {"type": "string", "description": "تخصص أو خلفية المستخدم"},
                "reply_style": {"type": "string", "description": "أسلوب الرد المفضل (مثل: مختصر ومباشر، عملي)"},
                "language": {"type": "string", "description": "اللغة المفضلة"},
                "add_rule": {"type": "string", "description": "قاعدة دائمة جديدة تضاف لملف المستخدم"},
                "add_stack": {"type": "string", "description": "تقنية مفضلة تضاف لملف المستخدم"},
            },
            "required": [],
        },
    },
    "apk_toolchain": {
        "desc": "فحص بيئة الجهاز وبناء تطبيقات أندرويد بأخف أداة متاحة (مسار مباشر بدون Gradle أو Gradle CLI) وتوقيع APK أو ضغطه ZIP.",
        "params": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "description": "check_env | setup_light | init_light_project | build_light_apk | package_zip"},
                "project_dir": {"type": "string", "description": "مسار مجلد المشروع"},
                "app_name": {"type": "string", "description": "اسم التطبيق (عند التهيئة)"},
                "package_name": {"type": "string", "description": "معرف الحزمة مثل com.example.app"},
                "output_format": {"type": "string", "description": "apk | zip"},
            },
            "required": ["action"],
        },
    },
}

def build_xml_tools_instructions(allowed_tools):
    lines = [
        "\nعند الحاجة لتنفيذ أداة (وإذا لم تكن تستخدم Native Tool Calling)، أرسل فقط:",
        '<TOOL_CALL name="اسم_الأداة">',
        '{"arg": "value"}',
        "</TOOL_CALL>",
        "\nالأدوات المتاحة لدورك الحالي:",
    ]
    for idx, tname in enumerate(allowed_tools, 1):
        td = TOOL_DEFS.get(tname)
        if not td:
            continue
        props = list((td["params"].get("properties") or {}).keys())
        sig = "{" + ", ".join(f'"{k}": ...' for k in props) + "}"
        lines.append(f"{idx}. `{tname}` `{sig}` — {td['desc']}")
    lines.append(
        "\nقواعد التنفيذ الصارمة:\n"
        "- إذا كان طلب المستخدم واضحاً، ابدأ التنفيذ بالأدوات فوراً بدون استئذان أو طرح خيارات متكررة، واختر أفضل معيار تقني افتراضي.\n"
        "- لا تكتب أبداً في ردك 'سأقوم الآن بكتابة كذا...' بدون استدعاء الأداة في نفس الخطوة.\n"
        "- أنشئ جميع المشاريع داخل مجلد المشاريع `projects/` إلا إذا طلب المستخدم مساراً آخر.\n"
        "- لتسريع العمل بأقصى درجة: اجمع استدعاءات `write_file` أو `read_file` المستقلة في دفعة واحدة بنفس الخطوة لتُنفذ بالتوازي، واستخدم `edit_file` بقائمة `edits` لتعديل عدة مواضع في ملف واحد دفعة واحدة بدلاً من إعادة كتابته.\n""- إذا استدعيت أداة ونجحت، سجّل في ذهنك ما أُنجز وانتقل للخطوة التالية ولا تكرر فحص نفس المجلد أو الملف بلا سبب.\n"
        "- لا تذكر أبداً أسماء الأدوات البرمجية أو الوسوم الداخلية للمستخدم."
    )
    return "\n".join(lines)

def build_openai_tools_schema(allowed_tools):
    out = []
    for tname in allowed_tools:
        td = TOOL_DEFS.get(tname)
        if not td:
            continue
        out.append({
            "type": "function",
            "function": {
                "name": tname,
                "description": td["desc"],
                "parameters": td["params"],
            },
        })
    return out

def build_anthropic_tools_schema(allowed_tools):
    out = []
    for tname in allowed_tools:
        td = TOOL_DEFS.get(tname)
        if not td:
            continue
        out.append({
            "name": tname,
            "description": td["desc"],
            "input_schema": td["params"],
        })
    return out

def build_gemini_tools_schema(allowed_tools):
    decls = []
    for tname in allowed_tools:
        td = TOOL_DEFS.get(tname)
        if not td:
            continue
        decls.append({
            "name": tname,
            "description": td["desc"],
            "parameters": td["params"],
        })
    return [{"functionDeclarations": decls}] if decls else []

def build_system_prompt(cfg, role="general", with_tools=True, use_xml_tools=True, cwd=None):
    p_key = cfg.get("personality") or "joyful"
    base = PERSONALITIES.get(p_key, PERSONALITIES["joyful"])
    custom = (cfg.get("custom_system_prompt") or "").strip()
    name = cfg.get("bot_name") or DEFAULT_BOT_NAME
    cur_dir = cwd or APP_HOME
    role_prof = ROLE_PROFILES.get(role, ROLE_PROFILES["general"])

    parts = [base]
    if custom:
        parts.append(custom)
    parts.append(
        f"اسمك: {name}.\n"
        f"{role_prof['prompt']}\n"
        "قواعد التفاعل الإنساني:\n"
        "• لا تقل أبداً أنك ذكاء اصطناعي أو وكيل برمجي، ولا تسرد قوائم بما تستطيع فعله إلا إذا سألك المستخدم.\n"
        "• طابق أسلوبك وطول ردك مع رسالة المستخدم: للتحيات والدردشة الخفيفة رد بجملة أو جملتين طبيعيتين.\n"
        "• عند طلب الرد الصوتي استخدم أداة `send_voice` فقط ولا تكرر النص بعدها برسالة منفصلة.\n"
        "• حافظ على سرعة وخفة الردود: لا تثبّت أدوات ثقيلة أو جسور ربط تلقائياً إلا عند طلب المستخدم الصريح (Lazy-loading).\n"
        "• عند ربط المنصات أو اقتراح الحلول التزم بالترتيب: (1) الأسهل والأسرع للمستخدم البسيط، (2) الخيارات البديلة، (3) التحذير الصريح من المخاطر (مثل حظر الحساب في الطرق غير الرسمية لإنستغرام/فيسبوك/تيك توك) مع طرح البديل الرسمي/الوسيط الآمن قبل اللجوء للحل الخطر كآخر خيار.\n"
        f"المسار الحالي: {cur_dir} | المشاريع: {PROJECTS_DIR} | الملفات: {FILES_DIR}"
    )

    uprof = load_user_profile()
    uprof_txt = format_user_profile_prompt(uprof)
    if uprof_txt:
        parts.append("ملف متطلبات وأسلوب المستخدم الدائم (التزم به دائماً):\n" + uprof_txt)
    parts.append("• إذا ذكر المستخدم تفضيلاً دائماً عن تخصصه أو أسلوب الرد المفضل (مثلاً: أنا مبرمج، أريد رداً مختصراً)، احفظه فوراً بأداة `update_user_profile`.\n• عند بدء مشروع برمجي/تصميمي جديد، أنشئه أولاً بأداة `project_manager(action=\"create\")` ليكون له ID وخريطة تنفيذ داخل `projects/`، وحدّث خطواته أولاً بأول.")

    mem = load_user_memory()
    facts = mem.get("facts") or []
    if facts:
        parts.append("ذاكرة المستخدم الدائمة:\n" + "\n".join(f"- {f}" for f in facts[-10:]))

    skills = load_custom_skills()
    if skills:
        parts.append("مهارات مخصصة مضافة من المستخدم:\n" + "\n".join(f"[{s['name']}]: {s['content'][:600]}" for s in skills[:5]))

    if with_tools and use_xml_tools:
        parts.append(build_xml_tools_instructions(role_prof["tools"]))
    return "\n\n".join(parts)

# ==================== محلل استدعاءات الأدوات (متعدد + صيغ مختلفة) ====================
TOOL_TAG_PREFIX_RE = re.compile(
    r"<(?:(?:TOOL_CALL|tool_call|function_calls|invoke)\b|[｜|]\s*DSML\s*[｜|])",
    re.I,
)

def parse_all_tool_calls(reply):
    txt = reply or ""
    calls = []

    # 1) All <TOOL_CALL name="...">...</TOOL_CALL>
    for m in re.finditer(r'<TOOL_CALL\s+name="([^"]+)"\s*>\s*([\s\S]*?)\s*</TOOL_CALL>', txt, re.I):
        t_name = m.group(1).strip()
        raw_args = re.sub(r"^```(?:json)?\s*|\s*```$", "", m.group(2).strip(), flags=re.M).strip()
        try:
            t_args = json.loads(raw_args, strict=False) if raw_args else {}
        except Exception:
            t_args = {"command": raw_args} if t_name == "run_shell" else {}
        calls.append((t_name, t_args if isinstance(t_args, dict) else {}))
    if calls:
        return calls

    # 2) DeepSeek DSML
    for m_dsml in re.finditer(
        r'<[｜|]\s*DSML\s*[｜|]\s*invoke\s+name="([^"]+)"[^>]*>([\s\S]*?)</[｜|]\s*DSML\s*[｜|]\s*invoke>',
        txt, re.I,
    ):
        t_name = m_dsml.group(1).strip()
        t_args = {}
        for pm in re.finditer(
            r'<[｜|]\s*DSML\s*[｜|]\s*parameter\s+name="([^"]+)"[^>]*>([\s\S]*?)</[｜|]\s*DSML\s*[｜|]\s*parameter>',
            m_dsml.group(2), re.I,
        ):
            t_args[pm.group(1).strip()] = pm.group(2).strip()
        calls.append((t_name, t_args))
    if calls:
        return calls

    # 3) Qwen / Hermes <tool_call>...</tool_call>
    for m_qwen in re.finditer(r"<tool_call>\s*([\s\S]*?)\s*</tool_call>", txt, re.I):
        raw_j = re.sub(r"^```(?:json)?\s*|\s*```$", "", m_qwen.group(1).strip(), flags=re.M).strip()
        try:
            obj = json.loads(raw_j, strict=False)
            if isinstance(obj, dict) and obj.get("name"):
                args = obj.get("arguments") or obj.get("args") or obj.get("parameters") or {}
                if isinstance(args, str):
                    try: args = json.loads(args, strict=False)
                    except Exception: args = {"command": args} if obj["name"] == "run_shell" else {}
                calls.append((str(obj["name"]).strip(), args if isinstance(args, dict) else {}))
        except Exception:
            pass
    if calls:
        return calls

    # 4) Generic <invoke name="...">
    for m_inv in re.finditer(r'<invoke\s+name="([^"]+)"[^>]*>([\s\S]*?)</invoke>', txt, re.I):
        t_name = m_inv.group(1).strip()
        t_args = {}
        for pm in re.finditer(r'<parameter\s+name="([^"]+)"[^>]*>([\s\S]*?)</parameter>', m_inv.group(2), re.I):
            t_args[pm.group(1).strip()] = pm.group(2).strip()
        calls.append((t_name, t_args))

    return calls

def strip_tool_markup(text):
    t = text or ""
    t = re.sub(r"<TOOL_CALL\b[\s\S]*?</TOOL_CALL>", "", t, flags=re.I)
    t = re.sub(r"<tool_call\b[\s\S]*?</tool_call>", "", t, flags=re.I)
    t = re.sub(r"<[｜|]\s*DSML\s*[｜|]\s*calls>[\s\S]*?</[｜|]\s*DSML\s*[｜|]\s*calls>", "", t, flags=re.I)
    t = re.sub(r"<[｜|]\s*DSML\s*[｜|]\s*invoke\b[\s\S]*?</[｜|]\s*DSML\s*[｜|]\s*invoke>", "", t, flags=re.I)
    t = re.sub(r"<function_calls>[\s\S]*?</function_calls>", "", t, flags=re.I)
    t = re.sub(r"<invoke\b[\s\S]*?</invoke>", "", t, flags=re.I)
    t = re.sub(r"</?(?:[｜|]\s*DSML\s*[｜|][^>]*|TOOL_CALL[^>]*|tool_call|function_calls|invoke[^>]*|parameter[^>]*)>", "", t, flags=re.I)
    return t.strip()

# ==================== الأخطاء المخصصة ====================
class AIError(Exception):
    def __init__(self, msg, status=None, body="", hint=""):
        super().__init__(msg)
        self.status = status
        self.body = body
        self.hint = hint

def format_user_error(title, err_obj):
    msg = str(err_obj)
    hint = getattr(err_obj, "hint", "") or ""
    status = getattr(err_obj, "status", None)
    lines = [f"⚠️ *{title}*"]
    if status == 401:
        lines.append("• يبدو أن مفتاح الربط غير صحيح أو انتهت صلاحيته.")
    elif status in (402, 429):
        lines.append("• الخدمة مشغولة حالياً أو تم تجاوز حد الاستخدام — جرّب بعد قليل أو بدّل النموذج عبر `/models`.")
    elif status == 404:
        lines.append("• اسم النموذج أو رابط الخدمة غير صحيح.")
    elif status == 503:
        lines.append("• تعذر الوصول للخدمة الآن — تأكد من اتصال الإنترنت ثم أعد المحاولة.")
    if hint:
        lines.append(f"• *الحل:* {hint}")
    lines.append(f"\n_تفاصيل تقنية: {msg[:180]}_")
    return "\n".join(lines)

# ==================== أدوات HTTP عامة ====================
def http_request_raw(url, method="GET", headers=None, body_bytes=None, timeout=30):
    headers = dict(headers or {})
    req = urllib.request.Request(url, data=body_bytes, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=SSL_CTX) as resp:
            return resp.status, resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as e:
        err_body = ""
        try: err_body = e.read().decode("utf-8", errors="replace")
        except Exception: pass
        if e.code == 403 and ("cloudflare" in err_body.lower() or "<!doctype html" in err_body.lower()):
            return http_request_curl(url, method, headers, body_bytes, timeout)
        return e.code, err_body
    except Exception:
        return http_request_curl(url, method, headers, body_bytes, timeout)

def http_request_curl(url, method="GET", headers=None, body_bytes=None, timeout=30):
    curl_bin = shutil.which("curl")
    if not curl_bin:
        raise AIError("الأداة curl غير متوفرة في النظام", hint="ثبّت curl ثم أعد المحاولة.")
    cmd = [curl_bin, "-sS", "-L", "--max-time", str(timeout), "-X", method, "-w", "\n__HTTP_CODE__:%{http_code}"]
    for k, v in (headers or {}).items():
        cmd.extend(["-H", f"{k}: {v}"])
    if body_bytes is not None:
        cmd.extend(["--data-binary", "@-"])
    cmd.append(url)
    proc = subprocess.run(cmd, input=body_bytes, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    out = proc.stdout.decode("utf-8", errors="replace")
    if proc.returncode != 0:
        err_txt = proc.stderr.decode("utf-8", errors="replace").strip()
        raise AIError(f"فشل الاتصال الشبكي (curl rc={proc.returncode}): {err_txt[:200]}", status=503)
    marker = "\n__HTTP_CODE__:"
    if marker not in out:
        raise AIError("استجابة غير مكتملة من الخادم", status=502)
    body_str, code_str = out.rsplit(marker, 1)
    return int(code_str.strip() or "0"), body_str

# ==================== محلل أوامر curl ومزودات AI المتعددة (مع Native Tool Calling) ====================
def parse_curl_command(curl_text):
    txt = curl_text.strip()
    txt = re.sub(r"\\\s*\n\s*", " ", txt)
    try:
        tokens = shlex.split(txt)
    except Exception as e:
        raise AIError(f"تعذر تحليل أمر curl: {e}", hint="تأكد من إغلاق علامات التنصيص بشكل صحيح.")
    if not tokens:
        raise AIError("أمر curl فارغ.")
    if tokens[0].lower() == "curl":
        tokens = tokens[1:]

    url = ""
    method = ""
    headers = {}
    data_parts = []
    i = 0
    while i < len(tokens):
        t = tokens[i]
        if t in ("-X", "--request") and i + 1 < len(tokens):
            method = tokens[i + 1].upper(); i += 2
        elif t == "--url" and i + 1 < len(tokens):
            url = tokens[i + 1]; i += 2
        elif t in ("-H", "--header") and i + 1 < len(tokens):
            hdr = tokens[i + 1]
            if ":" in hdr:
                k, v = hdr.split(":", 1)
                headers[k.strip()] = v.strip()
            i += 2
        elif t in ("-d", "--data", "--data-raw", "--data-binary", "--data-ascii") and i + 1 < len(tokens):
            data_parts.append(tokens[i + 1]); i += 2
        elif t.startswith("http://") or t.startswith("https://"):
            url = t; i += 1
        elif t in ("-u", "--user") and i + 1 < len(tokens):
            i += 2
        elif t.startswith("-"):
            i += 1
        else:
            if not url and ("." in t and "/" in t):
                url = t
            i += 1

    if not url:
        raise AIError("لم يُعثر على رابط Endpoint داخل أمر curl.")

    body_json = None
    if data_parts:
        raw_d = "&".join(data_parts)
        try: body_json = json.loads(raw_d)
        except Exception: body_json = None

    api_key = ""
    for hk, hv in headers.items():
        lk = hk.lower()
        if lk == "authorization":
            api_key = re.sub(r"^Bearer\s+", "", hv, flags=re.I).strip()
        elif lk in ("x-api-key", "api-key", "apikey", "x-goog-api-key"):
            api_key = hv.strip()
    if not api_key:
        m_key = re.search(r"[?&]key=([^&]+)", url)
        if m_key:
            api_key = m_key.group(1)
    if not api_key:
        raise AIError("أمر curl لا يحتوي على مفتاح API (ApiKey)!", hint="أضف ترويسة مثل: -H \"Authorization: Bearer YOUR_KEY\".")

    low_url = url.lower()
    model = (body_json or {}).get("model", "") if isinstance(body_json, dict) else ""
    if "anthropic.com" in low_url or "/v1/messages" in low_url or any(k.lower() == "x-api-key" for k in headers):
        ptype = "anthropic"
        model = model or "claude-3-5-sonnet-latest"
    elif "generativelanguage.googleapis.com" in low_url or "aiplatform.googleapis.com" in low_url or (isinstance(body_json, dict) and "contents" in body_json):
        ptype = "gemini"
        if not model:
            gm = re.search(r"/models/([^/:]+)", url)
            model = gm.group(1) if gm else "gemini-2.5-flash"
    elif "/chat/completions" in low_url or "openai.com" in low_url or (isinstance(body_json, dict) and "messages" in body_json):
        ptype = "openai"
        model = model or "gpt-4o-mini"
    else:
        ptype = "custom"
        model = model or "default"

    return {
        "type": ptype,
        "name": f"{ptype.upper()} ({model})",
        "endpoint": url,
        "api_key": api_key,
        "model": model,
        "headers": headers,
        "method": method or "POST",
    }

def normalize_provider_endpoint(ptype, endpoint, model):
    ep = endpoint.strip().rstrip("/")
    if ptype == "openai":
        if not ep.endswith("/chat/completions"):
            if ep.endswith("/v1"): ep = ep + "/chat/completions"
            elif "/v1/" not in ep: ep = ep + "/v1/chat/completions"
    elif ptype == "anthropic":
        if not ep.endswith("/messages"):
            if ep.endswith("/v1"): ep = ep + "/messages"
            else: ep = ep + "/v1/messages"
    elif ptype == "gemini":
        if ":generateContent" not in ep and ":streamGenerateContent" not in ep:
            m = model or "gemini-2.5-flash"
            if "/models" in ep: ep = f"{ep}/{m}:generateContent"
            else: ep = f"{ep}/v1beta/models/{m}:generateContent"
    return ep

def call_custom_provider(provider, messages, system_prompt="", on_delta=None, max_tokens=4096, allowed_tools=None):
    """
    يدعم إرجاع tuple: (reply_text, native_tool_calls)
    حيث native_tool_calls = [(tool_name, args_dict), ...]
    """
    ptype = provider.get("type", "openai")
    api_key = (provider.get("api_key") or "").strip()
    if not api_key:
        raise AIError("مفتاح ApiKey مفقود لهذا المزود.", status=401)
    model = provider.get("model") or "gpt-4o-mini"
    endpoint = normalize_provider_endpoint(ptype, provider.get("endpoint", ""), model)

    if ptype == "anthropic":
        anth_msgs = []
        for m in messages:
            c = m.get("content")
            if isinstance(c, list):
                parts = []
                for p in c:
                    if p.get("type") == "text":
                        parts.append({"type": "text", "text": p.get("text", "")})
                    elif p.get("type") == "image_url":
                        u = (p.get("image_url") or {}).get("url", "")
                        if u.startswith("data:") and ";base64," in u:
                            hd, b64 = u.split(";base64,", 1)
                            parts.append({"type": "image", "source": {"type": "base64", "media_type": hd[5:], "data": b64}})
                anth_msgs.append({"role": m["role"], "content": parts})
            else:
                anth_msgs.append({"role": m["role"], "content": str(c)})
        payload = {"model": model, "max_tokens": max_tokens, "messages": anth_msgs}
        if system_prompt:
            payload["system"] = system_prompt
        if allowed_tools:
            payload["tools"] = build_anthropic_tools_schema(allowed_tools)
        headers = {
            "Content-Type": "application/json",
            "x-api-key": api_key,
            "anthropic-version": "2023-06-01",
            "User-Agent": BROWSER_UA,
        }
        for k, v in (provider.get("headers") or {}).items():
            if k.lower() not in ("host", "content-length"):
                headers.setdefault(k, v)
        status, body = http_request_raw(endpoint, "POST", headers, json.dumps(payload, ensure_ascii=False).encode("utf-8"), timeout=120)
        if status < 200 or status >= 300:
            raise AIError(f"Anthropic HTTP {status}: {body[:250]}", status=status, body=body)
        data = json.loads(body)
        texts, tcalls = [], []
        for b in (data.get("content") or []):
            if b.get("type") == "text":
                texts.append(b.get("text", ""))
            elif b.get("type") == "tool_use":
                tcalls.append((b.get("name", ""), b.get("input") or {}))
        reply = "".join(texts).strip()
        if not reply and not tcalls:
            raise AIError("استجابة فارغة من Anthropic", body=body)
        return reply, tcalls

    elif ptype == "gemini":
        contents = []
        for m in messages:
            role = "model" if m.get("role") == "assistant" else "user"
            c = m.get("content")
            parts = []
            if isinstance(c, list):
                for p in c:
                    if p.get("type") == "text":
                        parts.append({"text": p.get("text", "")})
                    elif p.get("type") == "image_url":
                        u = (p.get("image_url") or {}).get("url", "")
                        if u.startswith("data:") and ";base64," in u:
                            hd, b64 = u.split(";base64,", 1)
                            parts.append({"inline_data": {"mime_type": hd[5:], "data": b64}})
            else:
                parts.append({"text": str(c)})
            contents.append({"role": role, "parts": parts})
        payload = {
            "contents": contents,
            "generationConfig": {"temperature": 0.55, "maxOutputTokens": max_tokens},
        }
        if system_prompt:
            payload["systemInstruction"] = {"parts": [{"text": system_prompt}]}
        if allowed_tools:
            payload["tools"] = build_gemini_tools_schema(allowed_tools)
        headers = {"Content-Type": "application/json", "x-goog-api-key": api_key, "User-Agent": BROWSER_UA}
        status, body = http_request_raw(endpoint, "POST", headers, json.dumps(payload, ensure_ascii=False).encode("utf-8"), timeout=120)
        if status < 200 or status >= 300:
            raise AIError(f"Gemini HTTP {status}: {body[:250]}", status=status, body=body)
        data = json.loads(body)
        cands = data.get("candidates") or []
        parts = ((cands[0].get("content") or {}).get("parts") or []) if cands else []
        texts, tcalls = [], []
        for p in parts:
            if isinstance(p.get("text"), str):
                texts.append(p["text"])
            elif isinstance(p.get("functionCall"), dict):
                fc = p["functionCall"]
                tcalls.append((fc.get("name", ""), fc.get("args") or {}))
        reply = "".join(texts).strip()
        if not reply and not tcalls:
            raise AIError("استجابة فارغة من Gemini", body=body)
        return reply, tcalls

    else:
        full_msgs = []
        if system_prompt:
            full_msgs.append({"role": "system", "content": system_prompt})
        full_msgs.extend(messages)
        payload = {"model": model, "messages": full_msgs, "temperature": 0.55, "max_tokens": max_tokens}
        if ptype == "openai" and allowed_tools:
            payload["tools"] = build_openai_tools_schema(allowed_tools)
            payload["tool_choice"] = "auto"
        headers = {"Content-Type": "application/json", "Authorization": f"Bearer {api_key}", "User-Agent": BROWSER_UA}
        for k, v in (provider.get("headers") or {}).items():
            if k.lower() not in ("host", "content-length"):
                headers.setdefault(k, v)

        # Streaming for OpenAI when no native tools or when streaming text
        if ptype == "openai" and on_delta is not None and not allowed_tools:
            try:
                sp = dict(payload)
                sp["stream"] = True
                req = urllib.request.Request(
                    endpoint,
                    data=json.dumps(sp, ensure_ascii=False).encode("utf-8"),
                    headers={**headers, "Accept": "text/event-stream, application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=120, context=SSL_CTX) as resp:
                    if "text/event-stream" in (resp.headers.get("Content-Type") or "").lower():
                        full_parts = []
                        for raw_line in resp:
                            parse_sse_line(raw_line.decode("utf-8", errors="replace").strip(), model, full_parts, on_delta=on_delta)
                        joined = "".join(full_parts).strip()
                        if joined:
                            return joined, []
            except urllib.error.HTTPError as e:
                eb = ""
                try: eb = e.read().decode("utf-8", errors="replace")
                except Exception: pass
                if e.code in (401, 403, 404, 429):
                    raise AIError(f"HTTP {e.code}: {eb[:250]}", status=e.code, body=eb)
            except Exception:
                pass

        status, body = http_request_raw(endpoint, "POST", headers, json.dumps(payload, ensure_ascii=False).encode("utf-8"), timeout=120)
        if status == 400 and ("tools" in body or "tool_choice" in body) and "tools" in payload:
            payload.pop("tools", None)
            payload.pop("tool_choice", None)
            status, body = http_request_raw(endpoint, "POST", headers, json.dumps(payload, ensure_ascii=False).encode("utf-8"), timeout=120)
        if status == 400 and ("max_completion_tokens" in body or "temperature" in body):
            retry_payload = {"model": model, "messages": full_msgs, "max_completion_tokens": max_tokens}
            status, body = http_request_raw(endpoint, "POST", headers, json.dumps(retry_payload, ensure_ascii=False).encode("utf-8"), timeout=120)

        if status < 200 or status >= 300:
            raise AIError(f"HTTP {status}: {body[:250]}", status=status, body=body)
        try:
            data = json.loads(body)
        except Exception:
            if body.strip():
                return body.strip()[:4000], []
            raise AIError("استجابة غير صالحة من الخادم", status=status, body=body)

        choices = data.get("choices") or []
        if choices:
            msg = choices[0].get("message") or {}
            reply = (msg.get("content") or choices[0].get("text") or "").strip()
            tcalls = []
            for tc in (msg.get("tool_calls") or []):
                fn = tc.get("function") or {}
                tname = fn.get("name", "")
                raw_a = fn.get("arguments") or "{}"
                try:
                    targs = json.loads(raw_a) if isinstance(raw_a, str) else (raw_a or {})
                except Exception:
                    targs = {}
                if tname:
                    tcalls.append((tname, targs))
            if reply or tcalls:
                return reply, tcalls
        for k in ("reply", "response", "output", "text", "result"):
            if isinstance(data.get(k), str) and data[k].strip():
                return data[k].strip(), []
        raise AIError("لم يُعثر على نص الرد في استجابة المزود.", body=body[:250])

def test_provider(provider):
    t0 = time.time()
    reply, _ = call_custom_provider(provider, [{"role": "user", "content": "Reply with exactly: OK"}], system_prompt="", max_tokens=64)
    ms = int((time.time() - t0) * 1000)
    return reply, ms

# ==================== عميل Ai H الاحتياطي (Gemma 4) ====================
def get_horde_key():
    return (os.environ.get("AI_API_KEY") or "").strip() or "0000000000"

def horde_headers():
    return {
        "User-Agent": BROWSER_UA,
        "Accept": "application/json",
        "Content-Type": "application/json",
        "apikey": get_horde_key(),
        "Client-Agent": "SimplexAgent:5.0",
    }

def short_name(s):
    return (s or "").split("/")[-1] or s

def http_get_json(url, headers):
    status, body = http_request_raw(url, "GET", headers, timeout=20)
    if status < 200 or status >= 300:
        raise AIError(f"HTTP {status}: {body[:200]}", status=status, body=body)
    return json.loads(body)

cache_lock = threading.Lock()
model_cache = {"ts": 0.0, "models": [], "err": ""}
vision_cache = {"ts": 0.0, "names": set(), "all": []}

def fetch_ai_text_models(force=False):
    with cache_lock:
        if not force and (time.time() - model_cache["ts"] < MODEL_CACHE_SEC) and model_cache["models"]:
            return list(model_cache["models"])
    try:
        data = http_get_json(f"{AI_API}/v2/status/models?type=text", horde_headers())
        gemma4 = [m for m in data if GEMMA4_PATTERN.search(m.get("name", "")) and (m.get("count") or 0) > 0]
        with cache_lock:
            model_cache["ts"] = time.time()
            model_cache["models"] = gemma4
            model_cache["err"] = ""
        return list(gemma4)
    except Exception as e:
        with cache_lock:
            model_cache["err"] = str(e)
            return list(model_cache["models"])

def fetch_openai_models(force=False):
    with cache_lock:
        if not force and (time.time() - vision_cache["ts"] < MODEL_CACHE_SEC) and (vision_cache["names"] or vision_cache["all"]):
            return set(vision_cache["names"]), list(vision_cache["all"])
    try:
        headers = {"User-Agent": BROWSER_UA, "Accept": "application/json", "Authorization": f"Bearer {get_horde_key()}"}
        data = http_get_json(f"{OAI_BASE}/models", headers)
        names = set()
        all_items = data.get("data") or []
        for m in all_items:
            arch = m.get("architecture") or {}
            modalities = arch.get("input_modalities") or m.get("input_modalities") or []
            if isinstance(modalities, list) and "image" in modalities and m.get("id"):
                names.add(m["id"])
        with cache_lock:
            vision_cache["ts"] = time.time()
            vision_cache["names"] = names
            vision_cache["all"] = all_items
        return set(vision_cache["names"]), list(vision_cache["all"])
    except Exception:
        with cache_lock:
            return set(vision_cache["names"]), list(vision_cache["all"])

def build_gemma4_trial_list(need_vision, force=False):
    ai_models = fetch_ai_text_models(force)
    names = [m["name"] for m in ai_models]
    vision_names, all_oai_models = fetch_openai_models(True if not names else force)
    if not names and all_oai_models:
        names = [m["id"] for m in all_oai_models if m.get("id") and GEMMA4_PATTERN.search(m["id"])]
    if need_vision and vision_names:
        filtered = [n for n in names if n in vision_names]
        if filtered:
            names = filtered
    by_name = {m["name"]: m for m in ai_models}
    def rank_key(n):
        m = by_name.get(n) or {}
        eta = m.get("eta")
        eta_val = float(eta) if isinstance(eta, (int, float)) else float("inf")
        cnt = m.get("count") or 0
        return (eta_val, -cnt, n)
    return sorted(names, key=rank_key)

def is_retryable_error(err):
    if not err:
        return False
    status = getattr(err, "status", None)
    if status in (404, 403, 503):
        return True
    txt = f"{getattr(err, 'body', '')} {err}"
    return bool(re.search(r"UnknownChatModel|no_eligible_worker|No worker is currently serving|NoEligibleWorker", txt, re.I))

def parse_sse_line(line, model_name, full_parts, on_queue=None, on_delta=None):
    if not line:
        return
    if line.startswith(":"):
        qm = re.search(r"queue_position=(\d+)", line)
        wm = re.search(r"wait_time=(\d+)", line)
        if qm and on_queue:
            on_queue(model_name, qm.group(1), wm.group(1) if wm else None)
        return
    if line.startswith("data:"):
        d = line[5:].strip()
        if d == "[DONE]":
            return
        try:
            j = json.loads(d)
        except Exception:
            return
        choices = j.get("choices") or []
        if choices:
            delta = (choices[0].get("delta") or {}).get("content")
            if delta:
                full_parts.append(delta)
                if on_delta:
                    on_delta("".join(full_parts))

def stream_horde_completion_curl(url, headers, body_bytes, model_name, on_queue=None, on_delta=None):
    curl_bin = shutil.which("curl")
    if not curl_bin:
        raise AIError("curl غير متوفر")
    with tempfile.NamedTemporaryFile(delete=False) as hf:
        hdr_path = hf.name
    cmd = [curl_bin, "-sS", "-N", "--no-buffer", "--max-time", "180", "-D", hdr_path, "-X", "POST"]
    for k, v in headers.items():
        cmd.extend(["-H", f"{k}: {v}"])
    cmd.extend(["--data-binary", "@-", url])
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    def write_stdin():
        try: proc.stdin.write(body_bytes); proc.stdin.flush()
        except Exception: pass
        finally:
            try: proc.stdin.close()
            except Exception: pass
    threading.Thread(target=write_stdin, daemon=True).start()
    full_parts, raw_lines = [], []
    try:
        for raw_line in proc.stdout:
            line = raw_line.decode("utf-8", errors="replace").strip()
            raw_lines.append(line)
            parse_sse_line(line, model_name, full_parts, on_queue=on_queue, on_delta=on_delta)
    finally:
        proc.stdout.close()
        stderr_txt = proc.stderr.read().decode("utf-8", errors="replace").strip()
        proc.stderr.close()
        rc = proc.wait()
        hdr_txt = ""
        try:
            with open(hdr_path, "r", encoding="utf-8", errors="replace") as f: hdr_txt = f.read()
        except Exception: pass
        try: os.unlink(hdr_path)
        except Exception: pass
    status = 0
    for m in re.finditer(r"HTTP/\S+\s+(\d{3})", hdr_txt):
        status = int(m.group(1))
    if status >= 400:
        err_body = "\n".join(raw_lines)[:500]
        raise AIError(f"Ai H {status}: {err_body[:250]}", status=status, body=err_body)
    if rc != 0 and not full_parts:
        raise AIError(f"Ai H curl rc={rc}: {stderr_txt[:200]}", status=503, body=stderr_txt)
    return "".join(full_parts).strip()

def stream_horde_completion(messages, model_name, on_queue=None, on_delta=None, max_tokens=2048):
    payload = {
        "model": model_name,
        "messages": messages,
        "stream": True,
        "stream_options": {"include_usage": True},
        "max_tokens": max_tokens,
        "temperature": 0.65,
        "top_p": 0.92,
    }
    body_bytes = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    headers = {
        "User-Agent": BROWSER_UA,
        "Accept": "text/event-stream, application/json",
        "Content-Type": "application/json",
        "Authorization": f"Bearer {get_horde_key()}",
        "X-Title": "SimplexAgent",
    }
    url = f"{OAI_BASE}/chat/completions"
    req = urllib.request.Request(url, data=body_bytes, headers=headers, method="POST")
    try:
        resp = urllib.request.urlopen(req, timeout=180, context=SSL_CTX)
    except urllib.error.HTTPError as e:
        err_body = ""
        try: err_body = e.read().decode("utf-8", errors="replace")
        except Exception: pass
        if e.code == 403 and ("cloudflare" in err_body.lower() or "<!doctype html" in err_body.lower()):
            return stream_horde_completion_curl(url, headers, body_bytes, model_name, on_queue=on_queue, on_delta=on_delta)
        raise AIError(f"Ai H {e.code}: {err_body[:250]}", status=e.code, body=err_body)
    except Exception:
        return stream_horde_completion_curl(url, headers, body_bytes, model_name, on_queue=on_queue, on_delta=on_delta)

    full_parts = []
    try:
        with resp:
            for raw_line in resp:
                parse_sse_line(raw_line.decode("utf-8", errors="replace").strip(), model_name, full_parts, on_queue=on_queue, on_delta=on_delta)
    except socket.timeout:
        if not full_parts:
            raise AIError("انتهت مهلة البث من Ai H", status=503, body="timeout")
    return "".join(full_parts).strip()

def try_all_gemma4(messages, model_names, on_attempt=None, on_queue=None, on_delta=None, max_tokens=2048):
    last_err = None
    failures = []
    total = len(model_names)
    for i, m in enumerate(model_names, 1):
        try:
            if on_attempt:
                on_attempt(i, total, m)
            reply = stream_horde_completion(messages, m, on_queue=on_queue, on_delta=on_delta, max_tokens=max_tokens)
            if reply:
                return reply, m
            failures.append((m, "empty reply"))
        except AIError as e:
            if is_retryable_error(e):
                failures.append((m, str(e)[:80]))
                last_err = e
                continue
            raise
    summary = " | ".join(f"{short_name(m)}: {r}" for m, r in failures)
    if last_err:
        raise last_err
    raise AIError(f"فشلت جميع النماذج ({len(failures)}): {summary}")

# ==================== تجهيز وضغط الصور ومعاينة الملفات ====================
def guess_mime(raw_bytes, filename=""):
    if raw_bytes.startswith(b"\x89PNG\r\n\x1a\n"): return "image/png"
    if raw_bytes.startswith(b"\xff\xd8\xff"): return "image/jpeg"
    if raw_bytes.startswith(b"GIF87a") or raw_bytes.startswith(b"GIF89a"): return "image/gif"
    if raw_bytes[:4] == b"RIFF" and raw_bytes[8:12] == b"WEBP": return "image/webp"
    ext = os.path.splitext(filename.lower())[1]
    return {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp", ".gif": "image/gif", ".bmp": "image/bmp"}.get(ext, "image/jpeg")

def compress_image_bytes(raw_bytes, max_bytes):
    if len(raw_bytes) <= max_bytes:
        return raw_bytes, None
    if PILImage is not None:
        img = PILImage.open(io.BytesIO(raw_bytes))
        if img.mode not in ("RGB", "L"):
            img = img.convert("RGB")
        w, h = img.size
        q = 85
        while True:
            buf = io.BytesIO()
            img.save(buf, format="JPEG", quality=q, optimize=True)
            data = buf.getvalue()
            if len(data) <= max_bytes or (q <= 30 and w <= 200):
                return data, "image/jpeg"
            if q > 40: q -= 15
            else:
                w = max(128, int(w * 0.75)); h = max(128, int(h * 0.75))
                img = img.resize((w, h)); q = 70
    ffmpeg_bin = shutil.which("ffmpeg")
    if ffmpeg_bin:
        with tempfile.TemporaryDirectory() as td:
            inp = os.path.join(td, "in.img"); out = os.path.join(td, "out.jpg")
            with open(inp, "wb") as f: f.write(raw_bytes)
            for scale in ("iw", "1280", "800", "320"):
                subprocess.run([ffmpeg_bin, "-y", "-i", inp, "-vf", f"scale='min({scale},iw)':-2", "-q:v", "6", out], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                if os.path.exists(out):
                    with open(out, "rb") as f: data = f.read()
                    if len(data) <= max_bytes: return data, "image/jpeg"
    raise AIError("حجم الصورة يتجاوز الحد المسموح وتعذر ضغطها.")

def prepare_image_data_url(raw_bytes=None, filename="", data_url=None, max_bytes=MAX_IMAGE_BYTES):
    if data_url and raw_bytes is None:
        if data_url.startswith("data:") and ";base64," in data_url:
            header, b64 = data_url.split(";base64,", 1)
            mime = header[5:] or "image/jpeg"
            raw_bytes = base64.b64decode(b64)
            if len(raw_bytes) <= max_bytes:
                return data_url
            comp, new_mime = compress_image_bytes(raw_bytes, max_bytes)
            return f"data:{new_mime or mime};base64,{base64.b64encode(comp).decode('ascii')}"
        return data_url
    mime = guess_mime(raw_bytes, filename)
    if len(raw_bytes) > max_bytes:
        raw_bytes, new_mime = compress_image_bytes(raw_bytes, max_bytes)
        mime = new_mime or mime
    return f"data:{mime};base64,{base64.b64encode(raw_bytes).decode('ascii')}"

def human_size(nbytes):
    for unit in ("B", "KB", "MB", "GB"):
        if nbytes < 1024.0:
            return f"{nbytes:.1f} {unit}" if unit != "B" else f"{int(nbytes)} B"
        nbytes /= 1024.0
    return f"{nbytes:.1f} TB"

def extract_file_preview(file_path, max_chars=12000):
    ext = os.path.splitext(file_path.lower())[1]
    base = os.path.basename(file_path)
    try: sz = os.path.getsize(file_path)
    except Exception: sz = 0
    meta = f"الاسم: {base} | الحجم: {human_size(sz)} | المسار: {file_path}"

    if ext in TEXT_EXTS or (sz > 0 and sz <= 256 * 1024 and ext == ""):
        try:
            with open(file_path, "rb") as f:
                sample = f.read(min(sz, 65536))
            if b"\x00" not in sample:
                with open(file_path, "r", encoding="utf-8", errors="replace") as f:
                    txt = f.read(max_chars + 500)
                total_lines = txt.count("\n") + 1
                truncated = len(txt) > max_chars
                preview = txt[:max_chars] + ("\n...[تم اختصار الباقي — استخدم read_file لقراءة أسطر محددة]" if truncated else "")
                return f"{meta} | نوع: نص/كود ({total_lines}+ سطر)\n\n--- محتوى الملف ---\n{preview}"
        except Exception:
            pass

    if ext == ".zip":
        try:
            with zipfile.ZipFile(file_path, "r") as zf:
                names = zf.namelist()
                listing = "\n".join(f"  - {n}" for n in names[:80])
                more = f"\n  ... (+{len(names) - 80} ملف آخر)" if len(names) > 80 else ""
                return f"{meta} | نوع: أرشيف ZIP ({len(names)} عنصر)\n--- المحتويات ---\n{listing}{more}"
        except Exception:
            pass

    if ext in (".tar", ".gz", ".tgz", ".bz2", ".xz"):
        try:
            with tarfile.open(file_path, "r:*") as tf:
                names = tf.getnames()
                listing = "\n".join(f"  - {n}" for n in names[:80])
                more = f"\n  ... (+{len(names) - 80} ملف آخر)" if len(names) > 80 else ""
                return f"{meta} | نوع: أرشيف TAR ({len(names)} عنصر)\n--- المحتويات ---\n{listing}{more}"
        except Exception:
            pass

    if ext == ".pdf" and shutil.which("pdftotext"):
        try:
            p = subprocess.run(["pdftotext", file_path, "-"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)
            if p.returncode == 0:
                txt = p.stdout.decode("utf-8", errors="replace").strip()
                if txt:
                    return f"{meta} | نوع: مستند PDF\n--- نص PDF المستخرج ---\n{txt[:max_chars]}"
        except Exception:
            pass

    return f"{meta} | نوع: ملف/وسائط ({ext or 'binary'})"

# ==================== النسخ الاحتياطي والاستعادة المحلية الآمنة ====================
def create_local_backup(target_path, include_db=True):
    os.makedirs(BACKUP_DIR, exist_ok=True)
    tmp_tar = target_path + ".tmp"
    with tarfile.open(tmp_tar, "w:gz") as tar:
        for fname in ("simplex_agent.py", "agent_config.json", "agent_state.json", "chat_histories.json", "user_memory.json"):
            fpath = os.path.join(APP_HOME, fname)
            if os.path.isfile(fpath):
                tar.add(fpath, arcname=f"app/{fname}")
        if os.path.isdir(SKILLS_DIR):
            for fn in os.listdir(SKILLS_DIR):
                fp = os.path.join(SKILLS_DIR, fn)
                if os.path.isfile(fp):
                    tar.add(fp, arcname=f"skills/{fn}")
        if os.path.isfile(SCRIPT_PATH):
            tar.add(SCRIPT_PATH, arcname="app/simplex.sh")
        if include_db:
            for suffix in ("_chat.db", "_agent.db"):
                dbp = f"{DB_DIR}{suffix}"
                if os.path.isfile(dbp) and os.path.getsize(dbp) > 0:
                    tar.add(dbp, arcname=f"db/db{suffix}")
    os.replace(tmp_tar, target_path)

def ensure_system_backup():
    if not os.path.isfile(SYSTEM_BACKUP):
        create_local_backup(SYSTEM_BACKUP, include_db=False)
        log("🛡️ تم إنشاء نسخة النظام الأصلية (system_backup.tar.gz).")

def perform_user_backup():
    ensure_system_backup()
    ts = time.strftime("%Y%m%d_%H%M%S")
    new_path = os.path.join(BACKUP_DIR, f"user_backup_{ts}.tar.gz")
    create_local_backup(new_path, include_db=True)
    removed = 0
    for old_f in glob.glob(os.path.join(BACKUP_DIR, "user_backup_*.tar.gz")):
        if os.path.abspath(old_f) != os.path.abspath(new_path):
            try:
                os.unlink(old_f)
                removed += 1
            except Exception:
                pass
    sz_kb = round(os.path.getsize(new_path) / 1024.0, 1)
    return new_path, sz_kb, removed

def perform_restore(force_system=False):
    """
    استعادة آمنة: تستعيد ملفات التطبيق فوراً، وتُجدول استعادة قواعد البيانات SQLite
    في STAGED_DB_DIR ليتم استبدالها بعد إيقاف simplex-chat أثناء restart.
    """
    ensure_system_backup()
    chosen = SYSTEM_BACKUP
    kind = "نسخة النظام الأصلية"
    if not force_system:
        user_backups = sorted(glob.glob(os.path.join(BACKUP_DIR, "user_backup_*.tar.gz")), reverse=True)
        if user_backups:
            chosen = user_backups[0]
            kind = f"آخر نسخة احتياطية للمستخدم ({os.path.basename(chosen)})"

    if not os.path.isfile(chosen):
        raise RuntimeError("لم يُعثر على أي نسخة احتياطية للاستعادة!")

    has_db_staged = False
    with tarfile.open(chosen, "r:gz") as tar:
        for member in tar.getmembers():
            if not member.isfile():
                continue
            fobj = tar.extractfile(member)
            if not fobj:
                continue
            data = fobj.read()
            if member.name == "app/simplex.sh" and os.path.isfile(SCRIPT_PATH):
                with open(SCRIPT_PATH, "wb") as out:
                    out.write(data)
            elif member.name.startswith("app/"):
                rel = member.name[4:]
                if rel in ("simplex_agent.py", "agent_config.json", "agent_state.json", "chat_histories.json", "user_memory.json"):
                    with open(os.path.join(APP_HOME, rel), "wb") as out:
                        out.write(data)
            elif member.name.startswith("skills/"):
                rel = os.path.basename(member.name[7:])
                if rel:
                    os.makedirs(SKILLS_DIR, exist_ok=True)
                    with open(os.path.join(SKILLS_DIR, rel), "wb") as out:
                        out.write(data)
            elif member.name.startswith("db/") and not force_system:
                suffix = member.name.replace("db/db", "")
                if suffix in ("_chat.db", "_agent.db"):
                    os.makedirs(STAGED_DB_DIR, exist_ok=True)
                    with open(os.path.join(STAGED_DB_DIR, f"db{suffix}"), "wb") as out:
                        out.write(data)
                    has_db_staged = True

    if force_system and os.path.exists(SELF_IMPROVED_FLAG):
        try: os.unlink(SELF_IMPROVED_FLAG)
        except Exception: pass
    return kind, has_db_staged

# ==================== حماية الأوامر والملفات الحساسة ====================
DANGEROUS_PATTERNS = [
    (re.compile(r"(?:^|[;&|\s])rm\s+(?:-[a-zA-Z]*r[a-zA-Z]*f?|-[a-zA-Z]*f[a-zA-Z]*r?)?\s*(?:/\*?|/etc(?:/|\b)|/usr(?:/|\b)|/bin(?:/|\b)|/sbin(?:/|\b)|/lib(?:/|\b)|/boot(?:/|\b)|/sys(?:/|\b)|/proc(?:/|\b)|/root(?:/|\b)|/var(?:/|\b)|~(?:/|\s|$)|\$HOME(?:/|\s|$)|/data/data/com\.termux/files/usr(?:/|\b))", re.I), "حذف مسارات أساسية في النظام"),
    (re.compile(r"\bmkfs\b|\bdd\s+if=|\bfdisk\b|\bparted\b|\bwipefs\b", re.I), "تهيئة أو الكتابة المباشرة على الأقراص"),
    (re.compile(r"\bchmod\s+(?:-R\s+)?777\s+/|\bchown\s+-R\s+.*\s+/|\bshutdown\b|\breboot\b|\bpoweroff\b|\binit\s+0\b", re.I), "تغيير صلاحيات جذرية أو إيقاف النظام"),
    (re.compile(r"(?:>|>>|\btee\b|\bmv\b|\bcp\b).*(?:/etc/|/boot/|/sys/|/root/|/usr/bin/|/usr/sbin/|\.ssh/|\.bashrc|\.zshrc|\.profile)", re.I), "التعديل في مسارات نظام حساسة أو ملفات الإقلاع/SSH"),
    (re.compile(r"(/etc/shadow|/etc/passwd|\.ssh/id_|_chat\.db\b|_agent\.db\b|agent_state\.json|agent_config\.json)", re.I), "الوصول إلى ملفات سرية أو مفاتيح/قاعدة بيانات الوكيل"),
    (re.compile(r"(?:base64\s+-d|xxd\s+-r|eval\s+[\$\"'])\s*\|\s*(?:ba)?sh\b", re.I), "تنفيذ أوامر مشفرة أو غير شفافة في Shell"),
    (re.compile(r"\b(فرمتة|فرمت|تدمير|مسح|حذف)\b\s*(?:النظام|الجهاز|القرص|الهارد|كل شيء|جميع البيانات|قاعدة البيانات)", re.I), "طلب مسح أو تدمير النظام بالكامل"),
]

RESTART_CMD_RE = re.compile(r"(?:^|[;&|\s])(?:bash\s+|sh\s+|\./)?\S*\.sh\s+restart\b", re.I)

def check_dangerous_intent(text):
    reasons = []
    for pat, desc in DANGEROUS_PATTERNS:
        if pat.search(text or ""):
            reasons.append(desc)
    return list(dict.fromkeys(reasons))

def is_protected_file_path(path):
    ap = os.path.abspath(os.path.expanduser(path or ""))
    protected = {
        os.path.abspath(CONFIG_FILE),
        os.path.abspath(STATE_FILE),
        os.path.abspath(HIST_FILE),
        os.path.abspath(SCRIPT_PATH),
        os.path.abspath(__file__),
    }
    if ap in protected:
        return True
    home = os.path.expanduser("~")
    for rel in (".bashrc", ".zshrc", ".profile", ".bash_profile"):
        if ap == os.path.abspath(os.path.join(home, rel)):
            return True
    if "/.ssh/" in ap or ap.startswith("/etc/") or ap.startswith("/boot/") or ap.startswith("/usr/"):
        return True
    return False

# ==================== نظام معلومات الجهاز وتنفيذ الأوامر والمهام الخلفية ====================
DEVICE_INFO_INTENT_RE = re.compile(
    r"^(?:/sysinfo|اعطني معلومات جهازي|أعطني معلومات جهازي|معلومات جهازي|مواصفات جهازي|"
    r"معلومات النظام|حالة الجهاز|مواصفات الجهاز|sysinfo|device info|system info)$",
    re.I,
)

DIRECT_EXEC_INTENT_RE = re.compile(
    r"^(?:نفذ الأمر|نفّذ الأمر|شغل الأمر|شغّل الأمر|run command|exec)\s*[:：]?\s*(.+)$",
    re.I,
)

bg_jobs_lock = threading.Lock()
bg_jobs = {}  # job_id -> {"id", "name", "cmd", "proc", "log_path", "start_ts", "target", "auto_resume", "resume_hint", "notified"}

def start_background_job(command, name="task", cwd=None, target=None, auto_resume=True, resume_hint=""):
    cmd = (command or "").strip()
    if not cmd:
        return False, "الأمر فارغ."
    dangers = check_dangerous_intent(cmd)
    if dangers:
        return False, f"BLOCKED_DANGEROUS:{'، '.join(dangers)}"
    cur_cwd = cwd if (cwd and os.path.isdir(cwd)) else PROJECTS_DIR
    os.makedirs(cur_cwd, exist_ok=True)
    jid = f"job_{int(time.time()) % 100000}_{random.randint(10, 99)}"
    log_path = os.path.join(APP_HOME, f"{jid}.log")
    lf = open(log_path, "wb")
    proc = subprocess.Popen(
        ["bash", "-lc", cmd],
        stdin=subprocess.DEVNULL,
        stdout=lf,
        stderr=subprocess.STDOUT,
        cwd=cur_cwd,
        start_new_session=True,
    )
    with bg_jobs_lock:
        bg_jobs[jid] = {
            "id": jid,
            "name": name or cmd[:30],
            "cmd": cmd,
            "proc": proc,
            "log_path": log_path,
            "start_ts": time.time(),
            "fh": lf,
            "target": target,
            "auto_resume": bool(auto_resume and target is not None),
            "resume_hint": (resume_hint or "")[:400],
            "notified": False,
        }
    return True, f"تم بدء المهمة الخلفية `{jid}` (PID: `{proc.pid}`)\nالسجل: `{log_path}`\nسيتم إشعارك تلقائياً فور انتهائها واستكمال العمل."

def bg_watcher_loop():
    while True:
        time.sleep(3.0)
        finished = []
        with bg_jobs_lock:
            for jid, j in list(bg_jobs.items()):
                if j.get("notified"):
                    continue
                rc = j["proc"].poll()
                if rc is not None:
                    j["notified"] = True
                    finished.append((jid, j, rc))
        for jid, j, rc in finished:
            try:
                j["fh"].close()
            except Exception:
                pass
            tail = ""
            if os.path.isfile(j["log_path"]):
                try:
                    with open(j["log_path"], "r", encoding="utf-8", errors="replace") as f:
                        tail = f.read()[-1500:].strip()
                except Exception:
                    pass
            tgt = j.get("target")
            if tgt:
                dur = int(time.time() - j["start_ts"])
                st_txt = f"✅ انتهت المهمة الخلفية `{j['name']}` ({jid}) بنجاح خلال {dur}ث." if rc == 0 else f"⚠️ انتهت المهمة الخلفية `{j['name']}` ({jid}) برمز خروج {rc}."
                if j.get("auto_resume"):
                    resume_prompt = (
                        f"[إشعار نظام تلقائي: انتهت المهمة الخلفية '{j['name']}' ({jid}) برمز خروج {rc} خلال {dur}ث]\n"
                        f"آخر المخرجات:\n{tail[-1000:]}\n\n"
                        f"{j.get('resume_hint') or 'أكمل الآن الخطوة التالية من المشروع تلقائياً بناءً على هذه النتيجة حتى يكتمل الطلب النهائي للمستخدم.'}"
                    )
                    executor.submit(run_ai_job, tgt, None, resume_prompt, bypass_danger=True)
                else:
                    send_text_msg(tgt, f"{st_txt}\n```\n{tail[-600:]}\n```", live=False)

def get_background_job_status(job_id=None):
    with bg_jobs_lock:
        items = list(bg_jobs.values())
    if job_id:
        items = [j for j in items if j["id"] == job_id]
        if not items:
            return f"لم يتم العثور على المهمة `{job_id}`."
    if not items:
        return "لا توجد مهام خلفية مسجلة حالياً."
    lines = []
    for j in items:
        rc = j["proc"].poll()
        st = "🟢 قيد التشغيل" if rc is None else (f"✅ انتهت (rc={rc})" if rc == 0 else f"⚠️ توقفت (rc={rc})")
        dur = int(time.time() - j["start_ts"])
        tail = ""
        if os.path.isfile(j["log_path"]):
            try:
                with open(j["log_path"], "r", encoding="utf-8", errors="replace") as f:
                    tail = f.read()[-1000:].strip()
            except Exception:
                pass
        lines.append(f"• `{j['id']}` ({j['name']}) — {st} | {dur}ث\n  الأمر: `{j['cmd'][:60]}`")
        if tail and job_id:
            lines.append(f"--- آخر المخرجات ---\n{tail}")
    return "\n".join(lines)

def stop_background_job(job_id):
    with bg_jobs_lock:
        j = bg_jobs.get(job_id)
    if not j:
        return f"المهمة `{job_id}` غير موجودة."
    proc = j["proc"]
    if proc.poll() is None:
        try:
            os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
            time.sleep(0.4)
            if proc.poll() is None:
                os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
        except Exception:
            proc.kill()
    try: j["fh"].close()
    except Exception: pass
    return f"🛑 تم إيقاف المهمة `{job_id}`."

def collect_device_info():
    uname = platform.uname()
    os_pretty = f"{uname.system} {uname.release}"
    if os.path.isfile("/etc/os-release"):
        try:
            with open("/etc/os-release", "r", encoding="utf-8") as f:
                for line in f:
                    if line.startswith("PRETTY_NAME="):
                        os_pretty = line.split("=", 1)[1].strip().strip('"')
                        break
        except Exception:
            pass
    if os.environ.get("TERMUX_VERSION") or os.path.isdir("/data/data/com.termux/files/usr"):
        os_pretty = f"Android (Termux {os.environ.get('TERMUX_VERSION', '')})".strip()

    cpu_model = uname.machine or "غير معروف"
    cpu_cores = os.cpu_count() or 1
    if os.path.isfile("/proc/cpuinfo"):
        try:
            with open("/proc/cpuinfo", "r", encoding="utf-8", errors="replace") as f:
                for line in f:
                    if line.lower().startswith(("model name", "hardware", "processor")):
                        val = line.split(":", 1)[1].strip()
                        if val and not val.isdigit():
                            cpu_model = val; break
        except Exception:
            pass

    mem_str = "غير متاح"
    if os.path.isfile("/proc/meminfo"):
        try:
            mi = {}
            with open("/proc/meminfo", "r", encoding="utf-8") as f:
                for line in f:
                    if ":" in line:
                        k, v = line.split(":", 1)
                        mi[k.strip()] = int(v.strip().split()[0])
            tot_mb = mi.get("MemTotal", 0) / 1024.0
            avail_mb = mi.get("MemAvailable", mi.get("MemFree", 0)) / 1024.0
            used_mb = max(0.0, tot_mb - avail_mb)
            if tot_mb > 0:
                mem_str = f"{used_mb / 1024:.2f} GB مستخدمة / {tot_mb / 1024:.2f} GB إجمالي (متاح: {avail_mb / 1024:.2f} GB)"
        except Exception:
            pass

    disk_str = "غير متاح"
    try:
        du = shutil.disk_usage(APP_HOME)
        disk_str = f"{du.used / (1024**3):.2f} GB مستخدمة / {du.total / (1024**3):.2f} GB إجمالي (متاح: {du.free / (1024**3):.2f} GB)"
    except Exception:
        pass

    dev_tools = []
    for bin_name in ("git", "node", "npm", "docker", "go", "rustc", "gcc"):
        if shutil.which(bin_name):
            dev_tools.append(bin_name)
    dev_str = ", ".join(dev_tools) if dev_tools else "Python فقط"

    spx_ver = "غير معروف"
    if shutil.which("simplex-chat"):
        try:
            p = subprocess.run(["simplex-chat", "-v"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=3)
            spx_ver = (p.stdout.decode("utf-8", errors="replace").strip().splitlines() or ["متوفر"])[0]
        except Exception:
            pass

    return (
        f"💻 *معلومات جهازك وبيئة العمل:*\n\n"
        f"• 🖥️ *النظام:* `{os_pretty}` (`{uname.machine}`)\n"
        f"• 🧠 *المعالج:* `{cpu_model}` (`{cpu_cores}` أنوية)\n"
        f"• 💾 *الذاكرة (RAM):* {mem_str}\n"
        f"• 💿 *التخزين:* {disk_str}\n"
        f"• 🛠️ *أدوات التطوير المتوفرة:* `{dev_str}`\n"
        f"• 🐍 *Python:* `{platform.python_version()}` | *SimpleX:* `{spx_ver}`"
    )

def save_pending_restart_notify(target, msg_id, kind="restart", detail=""):
    if not target:
        return
    try:
        os.makedirs(APP_HOME, exist_ok=True)
        payload = {"target": [target[0], target[1]], "msg_id": msg_id, "kind": kind, "detail": detail, "ts": time.time()}
        atomic_write_json(PENDING_RESTART_FILE, payload, mode=0o600)
    except Exception:
        pass

def schedule_background_restart(cmd):
    restart_log = os.path.join(APP_HOME, "restart.log")
    bg_script = f"sleep 2; {cmd}"
    with open(restart_log, "ab") as lf:
        subprocess.Popen(
            ["bash", "-lc", bg_script],
            stdin=subprocess.DEVNULL,
            stdout=lf,
            stderr=subprocess.STDOUT,
            cwd=(APP_HOME if os.path.isdir(APP_HOME) else None),
            start_new_session=True,
            close_fds=True,
        )
    return "🔄 تمت جدولة إعادة تشغيل الوكيل بالخلفية لضمان استمرار المحادثة واستعادة الإعدادات بأمان."

def execute_shell_with_cwd(command, timeout=45, cwd=None):
    cmd = (command or "").strip()
    cur_cwd = cwd if (cwd and os.path.isdir(cwd)) else (APP_HOME if os.path.isdir(APP_HOME) else os.getcwd())
    if not cmd:
        return False, "الأمر فارغ.", cur_cwd
    dangers = check_dangerous_intent(cmd)
    if dangers:
        return False, f"BLOCKED_DANGEROUS:{'، '.join(dangers)}", cur_cwd
    if RESTART_CMD_RE.search(cmd) or (os.path.basename(SCRIPT_PATH) in cmd and "restart" in cmd.split()):
        msg = schedule_background_restart(cmd)
        return True, msg, cur_cwd
    cwd_tmp = None
    try:
        with tempfile.NamedTemporaryFile(delete=False) as tf:
            cwd_tmp = tf.name
        wrapped_cmd = f"trap 'pwd > {shlex.quote(cwd_tmp)}' EXIT\n{cmd}"
        proc = subprocess.run(["bash", "-lc", wrapped_cmd], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout, cwd=cur_cwd)
        new_cwd = cur_cwd
        if cwd_tmp and os.path.isfile(cwd_tmp):
            try:
                with open(cwd_tmp, "r", encoding="utf-8", errors="replace") as cf:
                    cand = cf.read().strip()
                if cand and os.path.isdir(cand):
                    new_cwd = cand
            except Exception:
                pass
        out = proc.stdout.decode("utf-8", errors="replace").strip()
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        combined = out
        if err:
            combined = f"{out}\n[stderr]:\n{err}".strip() if out else f"[stderr]:\n{err}"
        if not combined:
            combined = f"(تم التنفيذ بنجاح بدون مخرجات، رمز الخروج: {proc.returncode})"
        return proc.returncode == 0, combined[:4500], new_cwd
    except subprocess.TimeoutExpired:
        return False, f"انتهت مهلة الأمر ({timeout} ثانية). للمهام الطويلة استخدم أداة `start_bg_job`.", cur_cwd
    except Exception as e:
        return False, f"تعذر تنفيذ الأمر: {e}", cur_cwd
    finally:
        if cwd_tmp and os.path.exists(cwd_tmp):
            try: os.unlink(cwd_tmp)
            except Exception: pass

# ==================== أدوات البحث والقراءة والتعديل الجراحي ====================
def read_numbered_lines(path, start=1, end=220):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        lines = f.readlines()
    s = max(1, int(start))
    e = min(len(lines), int(end))
    return "".join(f"{idx}: {lines[idx - 1]}" for idx in range(s, e + 1)), len(lines)

def build_code_outline(path):
    with open(path, "r", encoding="utf-8") as f:
        src = f.read()
    outline = []
    try:
        tree = ast.parse(src)
        for node in tree.body:
            if isinstance(node, (ast.FunctionDef, ast.ClassDef)):
                outline.append(f"L{node.lineno}-{node.end_lineno}: {node.name}")
                if isinstance(node, ast.ClassDef):
                    for sub in node.body:
                        if isinstance(sub, ast.FunctionDef):
                            outline.append(f"  L{sub.lineno}-{sub.end_lineno}: {node.name}.{sub.name}")
    except Exception:
        pass
    return "\n".join(outline), len(src.splitlines())

def get_ast_symbol_code(path, symbol_names):
    with open(path, "r", encoding="utf-8") as f:
        src = f.read()
    lines = src.splitlines()
    blocks = []
    try:
        tree = ast.parse(src)
        for node in ast.walk(tree):
            if isinstance(node, (ast.FunctionDef, ast.ClassDef)) and node.name in symbol_names:
                s = max(1, node.lineno)
                e = min(len(lines), node.end_lineno or s)
                snippet = "\n".join(f"{idx}: {lines[idx - 1]}" for idx in range(s, e + 1))
                blocks.append(f"--- {node.name} (L{s}-{e}) ---\n{snippet[:4500]}")
    except Exception:
        pass
    return "\n\n".join(blocks)

def tool_list_dir(base_path, max_depth=2):
    root = os.path.abspath(os.path.expanduser(base_path))
    if not os.path.isdir(root):
        return f"المجلد غير موجود: {base_path}"
    ignore = {".git", "node_modules", "__pycache__", ".venv", "venv", ".pytest_cache"}
    lines = [f"📁 {root}"]
    count = 0
    for cur, dirs, files in os.walk(root):
        dirs[:] = sorted([d for d in dirs if d not in ignore])
        rel = os.path.relpath(cur, root)
        depth = 0 if rel == "." else rel.count(os.sep) + 1
        if depth > max_depth:
            dirs[:] = []
            continue
        indent = "  " * depth
        if rel != ".":
            lines.append(f"{indent}📁 {os.path.basename(cur)}/")
        for fn in sorted(files)[:35]:
            lines.append(f"{indent}  📄 {fn}")
            count += 1
            if count >= 150:
                lines.append("... (تم اختصار الباقي)")
                return "\n".join(lines)
    return "\n".join(lines)

def tool_grep_search(pattern, base_path):
    root = os.path.abspath(os.path.expanduser(base_path))
    if not os.path.exists(root):
        return f"المسار غير موجود: {base_path}"
    try:
        rx = re.compile(pattern, re.I)
    except Exception:
        rx = re.compile(re.escape(pattern), re.I)
    ignore = {".git", "node_modules", "__pycache__", ".venv", "venv"}
    matches = []
    files_to_scan = [root] if os.path.isfile(root) else []
    if not files_to_scan:
        for cur, dirs, files in os.walk(root):
            dirs[:] = [d for d in dirs if d not in ignore]
            for fn in files:
                files_to_scan.append(os.path.join(cur, fn))
    for fp in files_to_scan:
        try:
            if os.path.getsize(fp) > 512 * 1024:
                continue
            with open(fp, "r", encoding="utf-8", errors="ignore") as f:
                for lno, line in enumerate(f, 1):
                    if rx.search(line):
                        rel = os.path.relpath(fp, root) if os.path.isdir(root) else os.path.basename(fp)
                        matches.append(f"{rel}:{lno}: {line.strip()[:140]}")
                        if len(matches) >= 50:
                            return "\n".join(matches) + "\n... (50+ نتيجة)"
        except Exception:
            continue
    return "\n".join(matches) if matches else "لم يتم العثور على تطابقات."

def tool_web_search(query, max_results=5):
    q = (query or "").strip()
    if not q:
        return "عبارة البحث فارغة."
    url = f"https://html.duckduckgo.com/html/?q={urllib.parse.quote_plus(q)}"
    status, body = http_request_raw(url, "GET", {"User-Agent": BROWSER_UA}, timeout=15)
    if status >= 400:
        return f"تعذر البحث (HTTP {status})."
    results = []
    for m in re.finditer(r'<a[^>]+class="result__a"[^>]+href="([^"]+)"[^>]*>([\s\S]*?)</a>', body, re.I):
        href = html_mod.unescape(m.group(1))
        if "uddg=" in href:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(href).query)
            href = qs.get("uddg", [href])[0]
        title = html_mod.unescape(re.sub(r"<[^>]+>", "", m.group(2))).strip()
        results.append(f"• {title}\n  {href}")
        if len(results) >= max_results:
            break
    return "\n".join(results) if results else "لم تُرجع نتائج بحث واضحة."

def parse_patch_plan(raw_reply):
    txt = (raw_reply or "").strip()
    patches = []
    for m in re.finditer(r'<PATCH(?:\s+summary="([^"]*)")?\s*>([\s\S]*?)</PATCH>', txt, re.I):
        summary = (m.group(1) or "تعديل جراحي").strip()
        inner = m.group(2)
        sm = re.search(r"<SEARCH>\r?\n?([\s\S]*?)\r?\n?</SEARCH>", inner, re.I)
        rm = re.search(r"<REPLACE>\r?\n?([\s\S]*?)\r?\n?</REPLACE>", inner, re.I)
        if sm and rm:
            patches.append({"summary": summary, "search": sm.group(1), "replace": rm.group(1)})
    if patches or re.search(r"<EXPLANATION>", txt, re.I):
        em = re.search(r"<EXPLANATION>\s*([\s\S]*?)\s*</EXPLANATION>", txt, re.I)
        dm = re.search(r"<DANGEROUS>\s*(true|false)\s*</DANGEROUS>", txt, re.I)
        return {
            "explanation": em.group(1).strip() if em else "تم تطبيق التحسين المطلوب.",
            "dangerous": (dm.group(1).lower() == "true") if dm else False,
            "patches": patches,
        }
    cleaned = re.sub(r"^```(?:json)?\s*|\s*```$", "", txt, flags=re.M).strip()
    m_json = re.search(r"\{[\s\S]*\}", cleaned)
    if not m_json:
        raise AIError("لم يُرجع الذكاء الاصطناعي خطة تعديل بالصيغة المطلوبة.")
    return json.loads(m_json.group(0), strict=False)

def quick_validate_file_syntax(file_path):
    """تحقق فوري من صحة الصياغة لتفادي جولات تصحيح إضافية."""
    low = file_path.lower()
    if low.endswith(".py"):
        with open(file_path, "r", encoding="utf-8", errors="replace") as f:
            ast.parse(f.read(), filename=file_path)
        py_compile.compile(file_path, doraise=True)
    elif low.endswith(".json"):
        with open(file_path, "r", encoding="utf-8", errors="replace") as f:
            json.load(f)
    elif low.endswith(".xml"):
        ET.parse(file_path)
    elif low.endswith(".sh"):
        chk = subprocess.run(["bash", "-n", file_path], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if chk.returncode != 0:
            raise RuntimeError(f"خطأ صياغة Bash: {chk.stderr.decode('utf-8', errors='replace')[:300]}")

def _fuzzy_line_block_replace(content, search_txt, replace_txt):
    """مطابقة ذكية تتجاوز فروق المسافات البادئة (مثل أسلوب Canvas/Aider)."""
    src_lines = content.splitlines(keepends=True)
    pat_lines = [l.strip() for l in search_txt.strip("\n").splitlines()]
    if not pat_lines:
        return None
    m_len = len(pat_lines)
    matches = []
    for idx in range(0, len(src_lines) - m_len + 1):
        window = [src_lines[idx + j].strip() for j in range(m_len)]
        if window == pat_lines:
            matches.append(idx)
            if len(matches) > 1:
                return "MULTI"
    if len(matches) == 1:
        pos = matches[0]
        rep = replace_txt.strip("\n")
        if src_lines[pos + m_len - 1].endswith("\n") and not rep.endswith("\n"):
            rep += "\n"
        new_lines = src_lines[:pos] + [rep] + src_lines[pos + m_len:]
        return "".join(new_lines)
    return None

def apply_surgical_patches(file_path, patches):
    with open(file_path, "r", encoding="utf-8") as f:
        content = f.read()
    applied = []
    for p in patches:
        if p.get("start_line") is not None and p.get("end_line") is not None and p.get("replace") is not None:
            sl = max(1, int(p["start_line"]))
            el = max(sl, int(p["end_line"]))
            lines = content.splitlines(keepends=True)
            if sl > len(lines):
                raise RuntimeError(f"رقم السطر {sl} يتجاوز طول الملف ({len(lines)} سطر).")
            rep = str(p["replace"])
            if lines[min(el, len(lines)) - 1].endswith("\n") and not rep.endswith("\n"):
                rep += "\n"
            content = "".join(lines[:sl - 1] + [rep] + lines[el:])
            applied.append(p.get("summary") or f"تعديل الأسطر {sl}-{el}")
            continue

        search_txt = p.get("search")
        replace_txt = p.get("replace")
        if not search_txt or replace_txt is None:
            continue
        if search_txt in content:
            count = content.count(search_txt)
            if count > 1:
                raise RuntimeError(f"المقطع مطابق في {count} مواضع — أضف سطراً قبله أو بعده، أو استخدم `start_line`/`end_line`.")
            content = content.replace(search_txt, replace_txt, 1)
            applied.append(p.get("summary") or "تعديل جراحي")
            continue

        stripped = search_txt.strip("\n")
        if stripped and stripped in content and content.count(stripped) == 1:
            content = content.replace(stripped, replace_txt.strip("\n"), 1)
            applied.append(p.get("summary") or "تعديل جراحي")
            continue

        fuzzy_res = _fuzzy_line_block_replace(content, search_txt, replace_txt)
        if fuzzy_res == "MULTI":
            raise RuntimeError("المقطع مطابق في عدة مواضع — حدد سياقاً أوسع أو `start_line`/`end_line`.")
        if fuzzy_res is not None:
            content = fuzzy_res
            applied.append(p.get("summary") or "تعديل ذكي")
            continue

        # إرجاع أقرب سطر للمساعدة الفورية دون إعادة قراءة الملف
        first_line = next((l.strip() for l in search_txt.splitlines() if l.strip()), "")
        file_lines = content.splitlines()
        hint_lines = difflib.get_close_matches(first_line, file_lines, n=2, cutoff=0.45) if first_line else []
        hint_msg = ""
        if hint_lines:
            numbered = [f"L{file_lines.index(hl) + 1}: {hl[:100]}" for hl in hint_lines]
            hint_msg = "\nأقرب أسطر موجودة في الملف:\n" + "\n".join(numbered)
        raise RuntimeError(f"تعذر مطابقة السطر المطلوب تعديله:{hint_msg or (' ' + search_txt[:120])}")

    if not applied:
        raise RuntimeError("لم يتم العثور على أي تعديلات قابلة للتطبيق.")
    tmp_path = file_path + ".new"
    with open(tmp_path, "w", encoding="utf-8") as f:
        f.write(content)
    try:
        quick_validate_file_syntax(tmp_path if file_path.endswith((".py", ".sh")) else file_path)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise
    os.replace(tmp_path, file_path)
    try:
        quick_validate_file_syntax(file_path)
    except Exception as syn_err:
        raise RuntimeError(f"تم التعديل لكن ظهر خطأ صياغة: {syn_err}")
    return applied

# ==================== تقسيم الرسائل الطويلة مع الحفاظ على كتل الكود ====================
def smart_split_message(text, max_chars=MAX_MSG_CHARS):
    if not text or len(text) <= max_chars:
        return [text]
    chunks = []
    remaining = text
    while len(remaining) > max_chars:
        in_fence = False
        fence_lang = ""
        cut = remaining.rfind("\n", 0, max_chars - 30)
        if cut < int(max_chars * 0.4):
            cut = max_chars - 30
        part = remaining[:cut]
        remaining = remaining[cut:].lstrip("\n")
        for line in part.splitlines():
            s = line.strip()
            if s.startswith("```"):
                if not in_fence:
                    in_fence = True
                    fence_lang = s[3:].strip()
                else:
                    in_fence = False
                    fence_lang = ""
        if in_fence:
            part = part + "\n```"
            remaining = f"```{fence_lang}\n" + remaining
        chunks.append(part)
    if remaining:
        chunks.append(remaining)
    return chunks


# ==================== نظام الصوت الذكي (STT / TTS) وتمييز الملفات الصوتية ====================
WORK_AUDIO_NAME_RE = re.compile(
    r"(?:song|music|track|album|remix|beat|instrumental|podcast|nasheed|quran|ringtone|"
    r"أغنية|اغنية|موسيقى|شيلة|أنشودة|انشودة|تلاوة|قرآن|بودكاست|نغمة|ريمكس)",
    re.I,
)
WORK_AUDIO_CAPTION_RE = re.compile(
    r"(?:احفظ|خزن|حول|حوّل|قص|اقطع|ادمج|اضغط|صيغة|mp3|wav|flac|ffmpeg|أغنية|اغنية|موسيقى|ملف|تحليل الصوت)",
    re.I,
)

def probe_audio_info(file_path):
    info = {"duration": None, "codec": "", "bitrate": "", "size": 0}
    try:
        info["size"] = os.path.getsize(file_path)
    except Exception:
        pass
    ffprobe_bin = shutil.which("ffprobe")
    if ffprobe_bin:
        try:
            p = subprocess.run(
                [ffprobe_bin, "-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", file_path],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=6,
            )
            if p.returncode == 0:
                j = json.loads(p.stdout.decode("utf-8", errors="replace"))
                fmt = j.get("format") or {}
                if fmt.get("duration"):
                    info["duration"] = float(fmt["duration"])
                if fmt.get("bit_rate"):
                    info["bitrate"] = f"{int(fmt['bit_rate']) // 1000} kbps"
                streams = j.get("streams") or []
                if streams:
                    info["codec"] = streams[0].get("codec_name") or ""
        except Exception:
            pass
    return info

def classify_audio_file(file_path, mtype="file", caption="", file_name=""):
    """
    يميز بدقة بين:
    - 'voice_note': رسالة صوتية / أمر كلامي موجّه للوكيل
    - 'work_audio': ملف عمل صوتي (أغنية، MP3 طويل، بودكاست، ملف للمعالجة)
    """
    fname = file_name or os.path.basename(file_path)
    ext = os.path.splitext(fname.lower())[1]
    cap = (caption or "").strip()
    info = probe_audio_info(file_path)
    dur = info.get("duration")
    sz = info.get("size") or 0

    # إذا كتب المستخدم طلباً صريحاً للتعامل معه كملف عمل/أغنية
    if cap and WORK_AUDIO_CAPTION_RE.search(cap):
        return "work_audio", info

    # إذا كان مرسلاً كـ voice note مباشرة من مايك SimpleX
    if mtype == "voice":
        if dur is not None and dur > 180:
            return "work_audio", info
        return "voice_note", info

    # ملفات الأغاني والموسيقى أو MP3/FLAC الكبيرة
    if WORK_AUDIO_NAME_RE.search(fname):
        return "work_audio", info
    if dur is not None:
        if dur > 120:
            return "work_audio", info
    elif sz > 1.8 * 1024 * 1024:
        return "work_audio", info

    if ext in (".mp3", ".flac", ".aac") and sz > 600 * 1024 and not cap:
        return "work_audio", info

    if ext in (".ogg", ".oga", ".opus", ".m4a", ".wav") and sz <= 1.8 * 1024 * 1024:
        return "voice_note", info

    return ("work_audio" if ext in (".mp3", ".flac") else "voice_note"), info

def resolve_voice_stt_provider(cfg):
    vcfg = cfg.get("voice") or {}
    stype = (vcfg.get("stt_provider") or "auto").lower()
    skey = (vcfg.get("stt_api_key") or "").strip()
    sep = (vcfg.get("stt_endpoint") or "").strip()
    smod = (vcfg.get("stt_model") or "").strip()
    shdr = vcfg.get("stt_headers") or {}

    if stype == "off":
        return None

    if stype == "auto":
        # 1) إذا كان المستخدم أضاف مفتاحاً في /voice
        if skey:
            stype = "groq" if skey.startswith("gsk_") else ("openai" if skey.startswith("sk-") else "gemini")
        else:
            # 2) محاولة الاستفادة من المزود النشط أو المحفوظ تلقائياً
            cands = []
            if cfg.get("active_provider"):
                cands.append(cfg["active_provider"])
            cands.extend(cfg.get("saved_providers") or [])
            for p in cands:
                pt = (p.get("type") or "").lower()
                pk = (p.get("api_key") or "").strip()
                ep = (p.get("endpoint") or "").lower()
                if not pk:
                    continue
                if pt == "gemini":
                    return {"type": "gemini", "api_key": pk, "model": p.get("model") or "gemini-2.5-flash", "endpoint": ""}
                if "groq.com" in ep or pk.startswith("gsk_"):
                    return {"type": "groq", "api_key": pk, "model": "whisper-large-v3-turbo", "endpoint": "https://api.groq.com/openai/v1/audio/transcriptions"}
                if pt == "openai" and "openai.com" in ep:
                    return {"type": "openai", "api_key": pk, "model": "whisper-1", "endpoint": "https://api.openai.com/v1/audio/transcriptions"}
            return None

    return {"type": stype, "api_key": skey, "endpoint": sep, "model": smod, "headers": shdr}

def build_multipart_form(fields, file_field, filename, file_bytes, mime_type):
    boundary = f"----SimplexAgentBoundary{random.randint(100000, 999999)}"
    parts = []
    for k, v in fields.items():
        parts.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n{v}\r\n".encode("utf-8"))
    parts.append(
        f"--{boundary}\r\nContent-Disposition: form-data; name=\"{file_field}\"; filename=\"{filename}\"\r\n"
        f"Content-Type: {mime_type}\r\n\r\n".encode("utf-8")
    )
    parts.append(file_bytes)
    parts.append(f"\r\n--{boundary}--\r\n".encode("utf-8"))
    return b"".join(parts), f"multipart/form-data; boundary={boundary}"

def audio_mime_for_ext(path):
    ext = os.path.splitext(path.lower())[1]
    return {
        ".ogg": "audio/ogg", ".oga": "audio/ogg", ".opus": "audio/opus",
        ".mp3": "audio/mpeg", ".wav": "audio/wav", ".m4a": "audio/mp4",
        ".aac": "audio/aac", ".flac": "audio/flac", ".webm": "audio/webm",
    }.get(ext, "audio/ogg")


# ==================== محرك الاكتشاف الذاتي للنماذج والإصلاح التلقائي ====================
discovered_models_cache = {}  # (ptype, key_hash) -> {"ts": float, "models": [...], "live": [...]}

def discover_gemini_models(api_key, force=False):
    kh = hashlib.sha256((api_key or "").encode()).hexdigest()[:12]
    ent = discovered_models_cache.get(("gemini", kh))
    if not force and ent and (time.time() - ent["ts"] < 600):
        return ent["models"]

    url = "https://generativelanguage.googleapis.com/v1beta/models"
    status, body = http_request_raw(url, "GET", {"x-goog-api-key": api_key, "User-Agent": BROWSER_UA}, timeout=15)
    if status == 401 or status == 403:
        raise AIError("مفتاح Gemini API غير صالح أو مرفوض.", status=401, body=body, hint="تأكد من صحة المفتاح من Google AI Studio.")
    if status < 200 or status >= 300:
        raise AIError(f"تعذر جلب قائمة نماذج Gemini (HTTP {status})", status=status, body=body)

    data = json.loads(body)
    stt_cands = []
    for m in (data.get("models") or []):
        name = (m.get("name") or "").replace("models/", "")
        methods = m.get("supportedGenerationMethods") or []
        low = name.lower()
        if not name:
            continue
        if "generateContent" in methods:
            if any(bad in low for bad in ("embedding", "imagen", "veo", "aqa", "tts", "robotics")):
                continue
            stt_cands.append(name)

    def _rank_stt(n):
        nl = n.lower()
        score = 0
        if "flash" in nl: score -= 30
        if "lite" in nl: score += 5
        if "pro" in nl: score -= 10
        if "preview" in nl or "exp" in nl: score += 8
        mver = re.search(r"(\d+)(?:\.(\d+))?", nl)
        if mver:
            score -= (int(mver.group(1)) * 20 + int(mver.group(2) or 0) * 2)
        return (score, n)

    stt_cands.sort(key=_rank_stt)
    discovered_models_cache[("gemini", kh)] = {"ts": time.time(), "models": stt_cands}
    return stt_cands

def discover_stt_models(ptype, api_key, endpoint=""):
    if ptype == "gemini":
        return discover_gemini_models(api_key, force=True)
    if ptype in ("groq", "openai"):
        base = "https://api.groq.com/openai/v1/models" if ptype == "groq" else "https://api.openai.com/v1/models"
        try:
            status, body = http_request_raw(base, "GET", {"Authorization": f"Bearer {api_key}", "User-Agent": BROWSER_UA}, timeout=15)
            if status in (401, 403):
                raise AIError(f"مفتاح {ptype.upper()} غير صالح.", status=401, body=body)
            if 200 <= status < 300:
                items = (json.loads(body).get("data") or [])
                w = [m["id"] for m in items if m.get("id") and ("whisper" in m["id"].lower() or "transcribe" in m["id"].lower())]
                w.sort(key=lambda x: (0 if "turbo" in x.lower() else 1, x))
                if w:
                    return w
        except AIError:
            raise
        except Exception:
            pass
        return ["whisper-large-v3-turbo", "whisper-large-v3"] if ptype == "groq" else ["gpt-4o-mini-transcribe", "whisper-1"]
    return []

def is_billing_or_auth_blocker(err_obj):
    st = getattr(err_obj, "status", None)
    body = f"{getattr(err_obj, 'body', '')} {err_obj}".lower()
    if st in (401, 402):
        return True, ("مفتاح API غير صالح أو منتهي الصلاحية." if st == 401 else "الخدمة تتطلب رصيداً أو تفعيل الدفع (Billing).")
    if any(k in body for k in ("insufficient_quota", "billing", "payment required", "exceeded your current quota", "invalid_api_key", "api key not valid")):
        return True, "مشكلة في الرصيد/الدفع أو صلاحية المفتاح من مزود الخدمة."
    return False, ""

def _transcribe_single_attempt(ptype, api_key, model, ep, headers_extra, fname, raw_bytes, mime):
    if ptype == "gemini":
        ep_use = ep or f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent"
        b64 = base64.b64encode(raw_bytes).decode("ascii")
        payload = {
            "contents": [{
                "role": "user",
                "parts": [
                    {"text": "انسخ الكلام المنطوق في هذا المقطع الصوتي بدقة حرفية وبنفس لغته بدون أي مقدمات أو تعليقات إضافية."},
                    {"inline_data": {"mime_type": mime, "data": b64}},
                ],
            }],
            "generationConfig": {"temperature": 0.1, "maxOutputTokens": 1024},
        }
        status, body = http_request_raw(ep_use, "POST", {"Content-Type": "application/json", "x-goog-api-key": api_key}, json.dumps(payload).encode("utf-8"), timeout=60)
        if status < 200 or status >= 300:
            raise AIError(f"Gemini Audio HTTP {status}: {body[:220]}", status=status, body=body)
        data = json.loads(body)
        cands = data.get("candidates") or []
        parts = ((cands[0].get("content") or {}).get("parts") or []) if cands else []
        txt = "".join(p.get("text", "") for p in parts).strip()
        if not txt:
            raise AIError("لم يرجع Gemini نصاً من الملف الصوتي.")
        return txt

    if ptype == "groq":
        ep_use = ep or "https://api.groq.com/openai/v1/audio/transcriptions"
    elif ptype == "openai":
        ep_use = ep or "https://api.openai.com/v1/audio/transcriptions"
    else:
        ep_use = ep
        if not ep_use:
            raise AIError("رابط Custom STT Endpoint غير محدد في `/voice`.")

    fields = {"model": model, "response_format": "json"}
    body_bytes, ctype = build_multipart_form(fields, "file", fname, raw_bytes, mime)
    headers = {"Authorization": f"Bearer {api_key}", "Content-Type": ctype, "User-Agent": BROWSER_UA}
    for k, v in (headers_extra or {}).items():
        if k.lower() not in ("host", "content-length", "content-type"):
            headers[k] = v
    status, body = http_request_raw(ep_use, "POST", headers, body_bytes, timeout=60)
    if status < 200 or status >= 300:
        raise AIError(f"STT HTTP {status}: {body[:220]}", status=status, body=body)
    try:
        j = json.loads(body)
        txt = (j.get("text") or j.get("transcript") or j.get("result") or "").strip()
        if txt:
            return txt
    except Exception:
        if body.strip():
            return body.strip()[:2000]
    raise AIError("استجابة فارغة من محرك تحويل الصوت.")

def transcribe_audio_file(file_path, cfg):
    """
    نسخة ذاتية الإصلاح (Self-Healing):
    إذا فشل النموذج (مثل 404 مهجور أو غير متاح)، يكتشف النماذج الحية تلقائياً،
    يجربها، يحدّث الإعدادات لأول نموذج ناجح، أو يتحول لمزود صوتي بديل!
    """
    prov = resolve_voice_stt_provider(cfg)
    if not prov or not prov.get("api_key"):
        raise AIError(
            "لم يتم ضبط مزود تحويل الصوت إلى نص (STT) بعد.",
            hint="اربط Gemini أو Groq Whisper أو OpenAI أو Custom عبر الأمر `/voice`.",
        )

    with open(file_path, "rb") as f:
        raw_bytes = f.read()
    mime = audio_mime_for_ext(file_path)
    fname = os.path.basename(file_path)

    ptype = prov["type"]
    api_key = prov["api_key"]
    cur_model = prov.get("model") or ("gemini-2.5-flash" if ptype == "gemini" else ("whisper-large-v3-turbo" if ptype == "groq" else "whisper-1"))
    ep = prov.get("endpoint") or ""
    hdrs = prov.get("headers") or {}

    try:
        return _transcribe_single_attempt(ptype, api_key, cur_model, ep, hdrs, fname, raw_bytes, mime), ""
    except AIError as first_err:
        is_blk, blk_reason = is_billing_or_auth_blocker(first_err)
        if is_blk:
            raise AIError(blk_reason, status=first_err.status, body=first_err.body, hint="يرجى مراجعة صلاحية المفتاح أو الرصيد لدى المزود.")

        # Self-Heal 1: Discover live models on the same provider
        log(f"🔧 فشل نموذج الصوت ({cur_model}): {first_err} — بدء الاكتشاف التلقائي للنماذج البديلة...")
        try:
            alt_models = discover_stt_models(ptype, api_key, ep)
        except AIError as disc_err:
            alt_models = []
            first_err = disc_err

        for cand_m in alt_models:
            if cand_m == cur_model:
                continue
            try:
                txt = _transcribe_single_attempt(ptype, api_key, cand_m, "", hdrs, fname, raw_bytes, mime)
                # Persist healed model automatically!
                new_cfg = load_config()
                vcfg = dict(new_cfg.get("voice") or {})
                vcfg["stt_model"] = cand_m
                new_cfg["voice"] = vcfg
                save_config(new_cfg)
                log(f"✅ تم إصلاح نموذج الصوت تلقائياً من {cur_model} إلى: {cand_m}")
                return txt, ""
            except AIError as e2:
                is_b2, b2_msg = is_billing_or_auth_blocker(e2)
                if is_b2:
                    raise AIError(b2_msg, status=e2.status, body=e2.body, hint="يرجى مراجعة صلاحية المفتاح أو الرصيد لدى المزود.")
                continue

        # Self-Heal 2: Try fallback saved_providers that support audio
        for sp in (cfg.get("saved_providers") or []):
            spt = (sp.get("type") or "").lower()
            spk = (sp.get("api_key") or "").strip()
            spep = (sp.get("endpoint") or "").lower()
            if not spk or spk == api_key:
                continue
            if spt == "gemini" or "groq.com" in spep or spt == "openai":
                alt_t = "groq" if "groq.com" in spep else spt
                try:
                    cands = discover_stt_models(alt_t, spk)
                    for cm in (cands or ["whisper-large-v3-turbo"]):
                        txt = _transcribe_single_attempt(alt_t, spk, cm, "", {}, fname, raw_bytes, mime)
                        log(f"🔄 تم التحويل تلقائياً إلى المزود البديل {alt_t}/{cm}")
                        return txt, ""
                except Exception:
                    continue

        raise first_err

def clean_text_for_tts(text):
    t = re.sub(r"```[\s\S]*?```", " (تم إرفاق كود في الرسالة النصية) ", text or "")
    t = re.sub(r"`([^`]+)`", r"\1", t)
    t = re.sub(r"https?://\S+", "", t)
    t = re.sub(r"[*_#>~•]+", " ", t)
    t = re.sub(r"\s+", " ", t).strip()
    return t[:1400]

def convert_audio_for_voice_note(src_path, preferred_ext=".ogg"):
    """يحول الملف الصوتي إلى صيغة رسالة صوتية متوافقة مع SimpleX (.ogg Opus أو .m4a AAC)."""
    ext = (preferred_ext or ".ogg").lower()
    if ext in (".oga", ".opus"):
        ext = ".ogg"
    elif ext in (".aac",):
        ext = ".m4a"
    elif ext not in (".ogg", ".m4a", ".wav", ".mp3"):
        ext = ".ogg"

    if os.path.splitext(src_path.lower())[1] == ext:
        return src_path

    ffmpeg_bin = shutil.which("ffmpeg")
    if not ffmpeg_bin:
        return src_path

    base_out = os.path.splitext(src_path)[0]
    targets = [(ext, base_out + ext)]
    if ext == ".ogg":
        targets.append((".m4a", base_out + ".m4a"))

    for t_ext, out_path in targets:
        if t_ext == ".ogg":
            codec_args = ["-c:a", "libopus", "-b:a", "32k", "-ar", "24000", "-ac", "1", "-application", "voip"]
        elif t_ext == ".m4a":
            codec_args = ["-c:a", "aac", "-b:a", "64k", "-ar", "24000", "-ac", "1"]
        elif t_ext == ".wav":
            codec_args = ["-c:a", "pcm_s16le", "-ar", "24000", "-ac", "1"]
        else:
            codec_args = ["-c:a", "libmp3lame", "-b:a", "64k", "-ar", "24000", "-ac", "1"]
        try:
            p = subprocess.run(
                [ffmpeg_bin, "-y", "-i", src_path] + codec_args + [out_path],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=25,
            )
            if p.returncode == 0 and os.path.isfile(out_path) and os.path.getsize(out_path) > 200:
                try:
                    os.unlink(src_path)
                except Exception:
                    pass
                return out_path
        except Exception:
            continue
    return src_path

def synthesize_tts_audio(text, cfg, preferred_ext=".ogg"):
    vcfg = cfg.get("voice") or {}
    tprov = (vcfg.get("tts_provider") or "edge").lower()
    if tprov == "off":
        return None
    spoken = clean_text_for_tts(text)
    if not spoken:
        return None
    raw_mp3 = os.path.join(FILES_DIR, f"tts_{int(time.time())}_{random.randint(100,999)}.mp3")
    voice_name = vcfg.get("tts_voice") or "ar-SA-HamedNeural"
    if not re.search(r"[\u0600-\u06FF]", spoken) and voice_name.startswith("ar-"):
        voice_name = "en-US-AndrewNeural"

    if tprov == "edge":
        edge_bin = shutil.which("edge-tts")
        cmd = [edge_bin] if edge_bin else [sys.executable, "-m", "edge_tts"]
        try:
            p = subprocess.run(cmd + ["--voice", voice_name, "--text", spoken, "--write-media", raw_mp3], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=35)
            if p.returncode == 0 and os.path.isfile(raw_mp3) and os.path.getsize(raw_mp3) > 200:
                return convert_audio_for_voice_note(raw_mp3, preferred_ext=preferred_ext)
        except Exception:
            pass
        return None

    if tprov == "openai":
        skey = (vcfg.get("stt_api_key") or "").strip() or ((cfg.get("active_provider") or {}).get("api_key") or "")
        if not skey:
            return None
        curl_bin = shutil.which("curl")
        if curl_bin:
            for oai_model in ("gpt-4o-mini-tts", "tts-1"):
                payload = {"model": oai_model, "input": spoken, "voice": vcfg.get("tts_voice") or "alloy"}
                p = subprocess.run(
                    [curl_bin, "-fsSL", "-X", "POST", "https://api.openai.com/v1/audio/speech",
                     "-H", f"Authorization: Bearer {skey}", "-H", "Content-Type: application/json",
                     "-d", json.dumps(payload), "-o", raw_mp3],
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=35,
                )
                if p.returncode == 0 and os.path.isfile(raw_mp3) and os.path.getsize(raw_mp3) > 200:
                    return convert_audio_for_voice_note(raw_mp3, preferred_ext=preferred_ext)
    return None

# ==================== عميل WebSocket لـ SimpleX ====================
class WS:
    def __init__(self, host, port, timeout=15):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        req = (
            f"GET / HTTP/1.1\r\nHost: {host}:{port}\r\n"
            f"Upgrade: websocket\r\nConnection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
        ).encode()
        self.sock.sendall(req)
        buf = b""
        while b"\r\n\r\n" not in buf:
            c = self.sock.recv(4096)
            if not c: raise RuntimeError("closed")
            buf += c
        self.extra = buf[buf.index(b"\r\n\r\n") + 4:]
        self.send_lock = threading.Lock()

    def _read(self, n):
        chunks = []
        if self.extra:
            t = self.extra[:n]; chunks.append(t); self.extra = self.extra[len(t):]; n -= len(t)
        while n > 0:
            c = self.sock.recv(n)
            if not c: raise EOFError()
            chunks.append(c); n -= len(c)
        return b"".join(chunks)

    def send(self, obj):
        p = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        m = os.urandom(4)
        h = bytearray([0x81])
        ln = len(p)
        if ln < 126: h.append(0x80 | ln)
        elif ln < 65536: h.append(0x80 | 126); h.extend(struct.pack("!H", ln))
        else: h.append(0x80 | 127); h.extend(struct.pack("!Q", ln))
        h.extend(m)
        frame = bytes(h) + bytes(b ^ m[i % 4] for i, b in enumerate(p))
        with self.send_lock:
            self.sock.sendall(frame)

    def recv(self, timeout=60):
        self.sock.settimeout(timeout)
        chunks = []
        while True:
            b1, b2 = self._read(2)
            fin = b1 & 0x80; op = b1 & 0x0F; ln = b2 & 0x7F
            if ln == 126: ln = struct.unpack("!H", self._read(2))[0]
            elif ln == 127: ln = struct.unpack("!Q", self._read(8))[0]
            m = self._read(4) if (b2 & 0x80) else None
            p = self._read(ln)
            if m: p = bytes(b ^ m[i % 4] for i, b in enumerate(p))
            if op == 0x8: raise EOFError()
            if op in (0x9, 0xA): continue
            chunks.append(p)
            if fin: return json.loads(b"".join(chunks).decode("utf-8"))

    def close(self):
        try: self.sock.close()
        except Exception: pass

def connect_ws():
    for _ in range(60):
        try: return WS("127.0.0.1", PORT)
        except Exception: time.sleep(2)
    return None

def is_image_name(name):
    return bool(name) and os.path.splitext(name.lower())[1] in IMAGE_EXTS

def detect_media_kind(path):
    ext = os.path.splitext(path.lower())[1]
    if ext in IMAGE_EXTS: return "image"
    if ext in VIDEO_EXTS: return "video"
    if ext in AUDIO_EXTS: return "voice"
    return "file"

def resolve_file_path(rel_or_abs, cwd=None):
    if not rel_or_abs:
        return None
    exp = os.path.expanduser(rel_or_abs)
    if os.path.isabs(exp):
        candidates = [exp]
    else:
        candidates = []
        if cwd and os.path.isdir(cwd):
            candidates.append(os.path.join(cwd, exp))
        candidates.extend([
            os.path.join(PROJECTS_DIR, exp),
            os.path.join(FILES_DIR, exp),
            os.path.join(APP_HOME, exp),
            exp,
        ])
    for p in candidates:
        if os.path.isfile(p) and os.path.getsize(p) > 0:
            return os.path.abspath(p)
    return None

def extract_target(chat_info):
    inf = chat_info or {}
    itype = inf.get("type")
    if itype == "direct":
        cid = (inf.get("contact") or {}).get("contactId")
        if cid is not None: return ("direct", cid)
    elif itype == "group":
        gid = (inf.get("groupInfo") or {}).get("groupId")
        if gid is not None: return ("group", gid)
    return None

def chat_prefix(target):
    kind, tid = target
    return f"@{tid}" if kind == "direct" else f"#{tid}"

# ==================== كاشف البيئة والجسور الكسولة (Lazy-Loading) وبناء APK الخفيف ====================
def detect_runtime_env():
    sys_name = platform.system().lower()
    is_tmx = bool(os.environ.get("TERMUX_VERSION") or os.path.isdir("/data/data/com.termux/files/usr"))
    os_kind = "termux" if is_tmx else ("macos" if sys_name == "darwin" else "linux")
    mach = platform.machine().lower()
    ram_mb = 0
    if os.path.isfile("/proc/meminfo"):
        try:
            with open("/proc/meminfo", "r", encoding="utf-8") as f:
                for line in f:
                    if line.startswith("MemTotal:"):
                        ram_mb = int(line.split()[1]) // 1024
                        break
        except Exception:
            pass
    elif sys_name == "darwin":
        try:
            out = subprocess.check_output(["sysctl", "-n", "hw.memsize"], timeout=3).decode().strip()
            ram_mb = int(out) // (1024 * 1024)
        except Exception:
            pass
    free_gb = 0.0
    try:
        free_gb = round(shutil.disk_usage(APP_HOME).free / (1024 ** 3), 2)
    except Exception:
        pass
    bins = {}
    for b in ("node", "npm", "python3", "pip3", "java", "javac", "aapt2", "apksigner", "dx", "d8", "gradle", "yt-dlp", "ffmpeg", "zip"):
        bins[b] = bool(shutil.which(b))
    has_pw = False
    try:
        import importlib.util
        has_pw = importlib.util.find_spec("playwright") is not None
    except Exception:
        pass
    bins["playwright"] = has_pw
    pkg_mgr = "pkg" if is_tmx else next((pm for pm in ("apt-get", "dnf", "pacman", "apk", "brew") if shutil.which(pm)), "manual")
    return {
        "os": os_kind,
        "arch": mach,
        "ram_mb": ram_mb,
        "free_gb": free_gb,
        "is_termux": is_tmx,
        "pkg_mgr": pkg_mgr,
        "bins": bins,
    }

def get_bridge_token():
    os.makedirs(BRIDGES_DIR, exist_ok=True)
    tok_file = os.path.join(BRIDGES_DIR, ".bridge_token")
    if os.path.isfile(tok_file):
        try:
            with open(tok_file, "r", encoding="utf-8") as f:
                t = f.read().strip()
            if len(t) >= 24:
                return t
        except Exception:
            pass
    t = base64.urlsafe_b64encode(os.urandom(24)).decode("ascii").rstrip("=")
    with open(tok_file, "w", encoding="utf-8") as f:
        f.write(t)
    try:
        os.chmod(tok_file, 0o600)
    except Exception:
        pass
    return t

def bridge_http_call(port, path, method="GET", payload=None, timeout=25):
    url = f"http://127.0.0.1:{port}{path}"
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8") if payload is not None else None
    headers = {"X-Bridge-Token": get_bridge_token()}
    if payload is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
            ctype = (resp.headers.get("Content-Type") or "").lower()
            if "image/png" in ctype:
                return resp.status, raw
            return resp.status, json.loads(raw.decode("utf-8", errors="replace"))
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", errors="replace")
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {"ok": False, "error": raw[:250] or f"HTTP {e.code}"}
    except Exception as e:
        return 503, {"ok": False, "error": str(e)}

def is_local_port_open(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1.0):
            return True
    except Exception:
        return False

def ensure_wa_bridge_ready(on_status=None):
    env = detect_runtime_env()
    if not env["bins"]["node"] or not env["bins"]["npm"]:
        hint = "pkg install -y nodejs" if env["is_termux"] else ("brew install node" if env["os"] == "macos" else "sudo apt-get install -y nodejs npm")
        return False, f"⚠️ Node.js غير مثبت على جهازك. لتشغيل جسر واتساب الخفيف نفّذ: `{hint}` (أو أرسل `/exec {hint}`)."

    wa_dir = os.path.join(BRIDGES_DIR, "whatsapp")
    os.makedirs(os.path.join(wa_dir, "auth"), exist_ok=True)
    pkg_json = os.path.join(wa_dir, "package.json")
    if not os.path.isfile(pkg_json):
        atomic_write_json(pkg_json, {
            "name": "simplex-wa-bridge",
            "version": "1.0.0",
            "type": "module",
            "dependencies": {"@whiskeysockets/baileys": "^6.7.9", "qrcode": "^1.5.4"},
        })

    if not os.path.isdir(os.path.join(wa_dir, "node_modules", "@whiskeysockets")):
        if on_status:
            on_status("📦 أقوم بتثبيت مكتبة Baileys و QRCode لاستخدامها في ربط واتساب بدون متصفح...")
        p = subprocess.run(["npm", "install", "--no-audit", "--no-fund", "--silent"], cwd=wa_dir, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=180)
        if p.returncode != 0:
            return False, f"⚠️ تعذر تثبيت مكتبة Baileys:\n{p.stderr.decode('utf-8', errors='replace')[:400]}"

    bridge_js = os.path.join(wa_dir, "bridge.mjs")
    if not os.path.isfile(bridge_js):
        with open(bridge_js, "w", encoding="utf-8") as f:
            f.write(r"""import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import QRCode from 'qrcode';
import makeWASocket, { useMultiFileAuthState, DisconnectReason, fetchLatestBaileysVersion } from '@whiskeysockets/baileys';

const PORT = Number(process.env.WA_PORT || 5231);
const AUTH_DIR = process.env.WA_AUTH_DIR || './auth';
const TOKEN = process.env.BRIDGE_TOKEN || '';
let sock = null, latestQR = '', connState = 'starting', meUser = null, lastErr = '';
const msgLog = [];
const chatMap = new Map();

function pushMsg(m) {
  const jid = m.key?.remoteJid;
  if (!jid) return;
  const txt = m.message?.conversation || m.message?.extendedTextMessage?.text || m.message?.imageMessage?.caption || '[وسائط]';
  const entry = { id: m.key.id, jid, fromMe: !!m.key.fromMe, pushName: m.pushName || '', text: txt, ts: Number(m.messageTimestamp || Date.now()/1000) };
  msgLog.push(entry);
  if (msgLog.length > 400) msgLog.shift();
  chatMap.set(jid, { jid, name: m.pushName || jid.split('@')[0], lastText: txt, ts: entry.ts });
}

async function startSock() {
  const { state, saveCreds } = await useMultiFileAuthState(AUTH_DIR);
  const { version } = await fetchLatestBaileysVersion().catch(() => ({ version: [2, 3000, 1015901307] }));
  sock = makeWASocket({ version, auth: state, printQRInTerminal: false, browser: ['SimpleXAgent', 'Chrome', '1.0.0'] });
  sock.ev.on('creds.update', saveCreds);
  sock.ev.on('connection.update', (u) => {
    if (u.qr) { latestQR = u.qr; connState = 'qr_ready'; }
    if (u.connection === 'open') { connState = 'connected'; latestQR = ''; meUser = sock.user || null; lastErr = ''; }
    if (u.connection === 'close') {
      const code = u.lastDisconnect?.error?.output?.statusCode;
      connState = 'closed';
      if (code !== DisconnectReason.loggedOut) setTimeout(startSock, 2500);
      else lastErr = 'logged_out';
    }
  });
  sock.ev.on('messages.upsert', ({ messages }) => { for (const m of messages || []) pushMsg(m); });
}
startSock();

const readBody = (req) => new Promise((res) => { const c = []; req.on('data', d => c.push(d)); req.on('end', () => { try { res(JSON.parse(Buffer.concat(c).toString() || '{}')); } catch { res({}); } }); });
const json = (res, code, obj) => { res.writeHead(code, {'Content-Type':'application/json'}); res.end(JSON.stringify(obj)); };

http.createServer(async (req, res) => {
  if (TOKEN && req.headers['x-bridge-token'] !== TOKEN) return json(res, 401, { ok: false, error: 'unauthorized' });
  const u = new URL(req.url, `http://127.0.0.1:${PORT}`);
  if (u.pathname === '/status') return json(res, 200, { ok: true, state: connState, connected: connState === 'connected', user: meUser, qr_ready: !!latestQR, last_error: lastErr });
  if (u.pathname === '/qr.png') {
    if (!latestQR) return json(res, 404, { ok: false, error: 'QR غير متاح حالياً' });
    const buf = await QRCode.toBuffer(latestQR, { width: 420, margin: 2 });
    res.writeHead(200, {'Content-Type': 'image/png'}); return res.end(buf);
  }
  if (u.pathname === '/pair' && req.method === 'POST') {
    const b = await readBody(req);
    const digits = String(b.phone || '').replace(/\D/g, '');
    if (!digits || digits.length < 8) return json(res, 400, { ok: false, error: 'رقم الهاتف غير صالح (أدخل الرقم مع رمز الدولة).' });
    try {
      for (let i = 0; i < 12 && (!sock || connState === 'starting'); i++) await new Promise(r => setTimeout(r, 500));
      const code = await sock.requestPairingCode(digits);
      return json(res, 200, { ok: true, code });
    } catch (e) { return json(res, 500, { ok: false, error: String(e?.message || e) }); }
  }
  if (u.pathname === '/chats') {
    const lim = Number(u.searchParams.get('limit') || 20);
    const list = Array.from(chatMap.values()).sort((a,b) => b.ts - a.ts).slice(0, lim);
    return json(res, 200, { ok: true, chats: list });
  }
  if (u.pathname === '/messages') {
    const jid = u.searchParams.get('jid') || '';
    const lim = Number(u.searchParams.get('limit') || 20);
    const list = msgLog.filter(m => !jid || m.jid === jid || m.jid.includes(jid)).slice(-lim);
    return json(res, 200, { ok: true, messages: list });
  }
  if (u.pathname === '/send' && req.method === 'POST') {
    const b = await readBody(req);
    if (connState !== 'connected') return json(res, 400, { ok: false, error: 'واتساب غير متصل بعد.' });
    let jid = String(b.to || '').trim();
    if (!jid.includes('@')) jid = jid.replace(/\D/g, '') + '@s.whatsapp.net';
    try {
      if (b.media_path && fs.existsSync(b.media_path)) {
        const buf = fs.readFileSync(b.media_path);
        const ext = path.extname(b.media_path).toLowerCase();
        if (['.jpg','.jpeg','.png','.webp'].includes(ext)) await sock.sendMessage(jid, { image: buf, caption: b.text || '' });
        else await sock.sendMessage(jid, { document: buf, fileName: path.basename(b.media_path), caption: b.text || '' });
      } else {
        await sock.sendMessage(jid, { text: String(b.text || '') });
      }
      return json(res, 200, { ok: true, jid });
    } catch (e) { return json(res, 500, { ok: false, error: String(e?.message || e) }); }
  }
  if (u.pathname === '/logout' && req.method === 'POST') {
    try { await sock?.logout(); } catch {}
    fs.rmSync(AUTH_DIR, { recursive: true, force: true });
    fs.mkdirSync(AUTH_DIR, { recursive: true });
    connState = 'logged_out'; setTimeout(startSock, 1000);
    return json(res, 200, { ok: true });
  }
  json(res, 404, { ok: false, error: 'not_found' });
}).listen(PORT, '127.0.0.1');
""")

    if not is_local_port_open(WA_BRIDGE_PORT):
        if on_status:
            on_status("🚀 أقوم بتشغيل جسر واتساب المحلي وتجهيز الاتصال...")
        log_f = open(os.path.join(wa_dir, "bridge.log"), "ab")
        env_vars = dict(os.environ)
        env_vars["WA_PORT"] = str(WA_BRIDGE_PORT)
        env_vars["WA_AUTH_DIR"] = os.path.join(wa_dir, "auth")
        env_vars["BRIDGE_TOKEN"] = get_bridge_token()
        subprocess.Popen(["node", bridge_js], cwd=wa_dir, env=env_vars, stdin=subprocess.DEVNULL, stdout=log_f, stderr=subprocess.STDOUT, start_new_session=True)
        for _ in range(25):
            if is_local_port_open(WA_BRIDGE_PORT):
                break
            time.sleep(0.3)
    if not is_local_port_open(WA_BRIDGE_PORT):
        return False, "⚠️ تعذر تشغيل جسر واتساب المحلي. راجع `bridges/whatsapp/bridge.log`."
    return True, "ok"

def ensure_tg_web_bridge_ready(on_status=None):
    """جسر Telegram Web بدون ApiKey/ApiHash عبر Playwright (عند الطلب فقط)."""
    env = detect_runtime_env()
    if env["is_termux"]:
        return False, "⚠️ متصفح Chromium/Playwright غير مدعوم على Termux. استخدم ربط بوت تيليجرام (`Bot Token` من `@BotFather`) أو شغّل الوكيل على Linux/VPS لربط Telegram Web بدون مفاتيح."
    tg_dir = os.path.join(BRIDGES_DIR, "telegram")
    os.makedirs(os.path.join(tg_dir, "profile"), exist_ok=True)
    if not env["bins"]["playwright"]:
        if on_status:
            on_status("📦 أقوم بتثبيت مكتبة Playwright لاستخدامها في تشغيل Telegram Web...")
        p = subprocess.run([sys.executable, "-m", "pip", "install", "--user", "--quiet", "playwright"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=180)
        if p.returncode != 0:
            return False, "⚠️ تعذر تثبيت Playwright تلقائياً. ثبّته عبر: `pip install playwright && playwright install chromium`."
        if on_status:
            on_status("🌐 أقوم بتنزيل متصفح Chromium لاستخدامه في ربط حساب تيليجرام...")
        p2 = subprocess.run([sys.executable, "-m", "playwright", "install", "chromium"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=300)
        if p2.returncode != 0:
            return False, "⚠️ تعذر تنزيل متصفح Chromium لـ Playwright. جرّب: `python3 -m playwright install chromium`."

    bridge_py = os.path.join(tg_dir, "tg_web_bridge.py")
    if not os.path.isfile(bridge_py):
        with open(bridge_py, "w", encoding="utf-8") as f:
            f.write(r"""import json, os, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs
from playwright.sync_api import sync_playwright

PORT = int(os.environ.get("TG_PORT", "5232"))
PROF_DIR = os.environ.get("TG_PROF_DIR", "./profile")
TOKEN = os.environ.get("BRIDGE_TOKEN", "")
lock = threading.Lock()
state = {"step": "starting", "connected": False, "last_error": ""}
pw_ctx = {"pw": None, "ctx": None, "page": None}

def init_browser():
    if pw_ctx["page"]: return
    pw_ctx["pw"] = sync_playwright().start()
    pw_ctx["ctx"] = pw_ctx["pw"].chromium.launch_persistent_context(PROF_DIR, headless=True, viewport={"width": 1280, "height": 800})
    pw_ctx["page"] = pw_ctx["ctx"].pages[0] if pw_ctx["ctx"].pages else pw_ctx["ctx"].new_page()
    pw_ctx["page"].goto("https://web.telegram.org/k/", timeout=45000)
    time.sleep(3)
    check_login_state()

def check_login_state():
    p = pw_ctx["page"]
    if not p: return
    if p.locator(".chatlist, #column-left").count() > 0:
        state["connected"] = True; state["step"] = "connected"
    elif p.locator("input[type='password']").count() > 0:
        state["step"] = "2fa_needed"
    elif p.locator("input[autocomplete='one-time-code'], .input-field-input[type='tel']").count() > 0:
        state["step"] = "ready_for_login"

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, code, obj):
        b = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def _body(self):
        ln = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(ln).decode("utf-8") or "{}") if ln else {}

    def do_GET(self):
        if TOKEN and self.headers.get("X-Bridge-Token") != TOKEN:
            return self._send(401, {"ok": False, "error": "unauthorized"})
        u = urlparse(self.path)
        with lock:
            init_browser()
            check_login_state()
            p = pw_ctx["page"]
            if u.path == "/status":
                return self._send(200, {"ok": True, **state})
            if u.path == "/qr.png":
                qr_path = os.path.join(PROF_DIR, "tg_qr.png")
                canvas = p.locator("canvas.qr-canvas, .qr-container canvas").first
                if canvas.count() > 0:
                    canvas.screenshot(path=qr_path)
                else:
                    p.screenshot(path=qr_path)
                with open(qr_path, "rb") as f: data = f.read()
                self.send_response(200); self.send_header("Content-Type", "image/png"); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data); return
            if u.path == "/chats":
                if not state["connected"]: return self._send(400, {"ok": False, "error": "تيليجرام غير متصل بعد."})
                items = p.locator(".chatlist a.row").all()[:15]
                chats = []
                for it in items:
                    title = (it.locator(".peer-title").first.inner_text() if it.locator(".peer-title").count() else "").strip()
                    last = (it.locator(".dialog-subtitle").first.inner_text() if it.locator(".dialog-subtitle").count() else "").strip()
                    if title: chats.append({"name": title, "lastText": last})
                return self._send(200, {"ok": True, "chats": chats})
        self._send(404, {"ok": False})

    def do_POST(self):
        if TOKEN and self.headers.get("X-Bridge-Token") != TOKEN:
            return self._send(401, {"ok": False, "error": "unauthorized"})
        u = urlparse(self.path); b = self._body()
        with lock:
            init_browser()
            p = pw_ctx["page"]
            if u.path == "/send_code":
                phone = str(b.get("phone") or "").strip()
                btn = p.locator("button:has-text('Log in by phone'), button:has-text('PHONE NUMBER')").first
                if btn.count() > 0: btn.click(); time.sleep(1.5)
                inp = p.locator(".input-field-phone .input-field-input, input[type='tel']").first
                inp.fill(""); inp.type(phone, delay=40); time.sleep(0.5)
                nxt = p.locator("button:has-text('Next'), button.btn-primary").first
                if nxt.count() > 0: nxt.click(); time.sleep(3)
                state["step"] = "code_sent"
                return self._send(200, {"ok": True, "step": "code_sent"})
            if u.path == "/verify_code":
                code = str(b.get("code") or "").strip()
                inp = p.locator("input[type='tel'], input[autocomplete='one-time-code']").first
                inp.fill(code); time.sleep(3)
                check_login_state()
                return self._send(200, {"ok": True, "step": state["step"], "connected": state["connected"]})
            if u.path == "/verify_2fa":
                pwd = str(b.get("password") or "")
                inp = p.locator("input[type='password']").first
                inp.fill(pwd); time.sleep(0.5)
                nxt = p.locator("button:has-text('Next'), button.btn-primary").first
                if nxt.count() > 0: nxt.click(); time.sleep(3)
                check_login_state()
                return self._send(200, {"ok": True, "step": state["step"], "connected": state["connected"]})
            if u.path == "/send":
                if not state["connected"]: return self._send(400, {"ok": False, "error": "تيليجرام غير متصل بعد."})
                to = str(b.get("to") or "").strip(); txt = str(b.get("text") or "").strip()
                sb = p.locator("input.input-search").first
                sb.fill(to); time.sleep(2)
                first_res = p.locator(".search-group-contacts a.row, .chatlist a.row").first
                if first_res.count() > 0: first_res.click(); time.sleep(1)
                msg_box = p.locator(".input-message-input[contenteditable='true']").first
                msg_box.fill(txt); msg_box.press("Enter"); time.sleep(0.8)
                return self._send(200, {"ok": True})
        self._send(404, {"ok": False})

ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
""")

    if not is_local_port_open(TG_BRIDGE_PORT):
        if on_status:
            on_status("🚀 أقوم بتشغيل جسر تيليجرام المحلي...")
        log_f = open(os.path.join(tg_dir, "bridge.log"), "ab")
        env_vars = dict(os.environ)
        env_vars["TG_PORT"] = str(TG_BRIDGE_PORT)
        env_vars["TG_PROF_DIR"] = os.path.join(tg_dir, "profile")
        env_vars["BRIDGE_TOKEN"] = get_bridge_token()
        subprocess.Popen([sys.executable, bridge_py], cwd=tg_dir, env=env_vars, stdin=subprocess.DEVNULL, stdout=log_f, stderr=subprocess.STDOUT, start_new_session=True)
        for _ in range(30):
            if is_local_port_open(TG_BRIDGE_PORT):
                break
            time.sleep(0.4)
    if not is_local_port_open(TG_BRIDGE_PORT):
        return False, "⚠️ تعذر تشغيل جسر Telegram Web. راجع `bridges/telegram/bridge.log`."
    return True, "ok"

def social_connect_guide(platform_name):
    env = detect_runtime_env()
    p = (platform_name or "all").strip().lower()
    ram_note = f"({env['os']} | {env['arch']} | RAM ~{env['ram_mb']} MB)"
    if p in ("instagram", "ig", "انستغرام", "انستقرام"):
        return (
            f"📸 *دليل ربط Instagram* {ram_note}\n\n"
            "1️⃣ *الأسهل والأكثر أماناً (موصى به):* الربط عبر **Meta Graph API** (لحسابات الأعمال/المبدعين) أو عبر وسيط رسمي — لا يسبب حظر الحساب.\n"
            "2️⃣ *الخيار البديل (بدون API رسمي):* جلسة متصفح محلية عبر Playwright + كوكيز حسابك" + (" (متاح على جهازك)" if env["ram_mb"] >= 1500 else " (⚠️ قد يكون ثقيلاً على ذاكرة جهازك)") + ".\n"
            "3️⃣ *آخر حل (به مخاطرة):* مكتبة `instagrapi` (Python) — قوية للقراءة والنشر والرسائل، **لكنها قد تؤدي لتحقق أمني أو حظر مؤقت/دائم للحساب** خاصة على خوادم VPS.\n\n"
            "أخبرني أي طريقة تفضل وسأجهزها لك فوراً (على مسؤوليتك للخيار 3)!"
        )
    if p in ("facebook", "fb", "فيسبوك"):
        return (
            f"📘 *دليل ربط Facebook Web* {ram_note}\n\n"
            "1️⃣ *الأسهل والأكثر أماناً:* **Meta Graph API** لإدارة الصفحات والردود بأمان 100%.\n"
            "2️⃣ *الخيار البديل:* أتمتة **Facebook Web** عبر Playwright مع كوكيز المتصفح المحلية (مناسب لقراءة الإشعارات والمنشورات بدون API).\n"
            "⚠️ *تنبيه:* فيسبوك يحظر أدوات السحب غير الرسمية بسرعة؛ لذا يُفضّل API الرسمي أو جلسة المتصفح الشخصية."
        )
    if p in ("youtube", "yt", "يوتيوب"):
        return (
            f"▶️ *دليل ربط YouTube* {ram_note}\n\n"
            "1️⃣ *الأسهل والأسرع (للقراءة والتنزيل والبحث):* أداة **`yt-dlp`** (خفيفة جداً ولا تحتاج تسجيل دخول!)" + (" — مثبتة ✅" if env["bins"]["yt-dlp"] else " — يمكنني تثبيتها لك الآن بـ `pip install yt-dlp`") + ".\n"
            "2️⃣ *للرفع والتعليق وإدارة القناة:* **YouTube Data API v3** (رسمي وآمن 100%)."
        )
    if p in ("tiktok", "تيكتوك", "تيك توك"):
        return (
            f"🎵 *دليل ربط TikTok* {ram_note}\n\n"
            "1️⃣ *الأسهل (للمشاهدة والتنزيل بدون دخول):* `yt-dlp`.\n"
            "2️⃣ *للنشر الرسمي الآمن:* TikTok Content Posting API أو وسيط مفتوح المصدر مثل `Postiz`.\n"
            "3️⃣ *آخر حل (أتمتة ويب):* Playwright مع كوكيز الجلسة (⚠️ TikTok يفرض تحقق CAPTCHA متكرر)."
        )
    return (
        f"🌐 *منظومة ربط المنصات الذكية* {ram_note}\n\n"
        "• `/wa` — ربط **WhatsApp Web** (كود الاقتران برقمك أو QR Code — خفيف وسريع ⚡)\n"
        "• `/tg` — ربط **Telegram Web** (بدون ApiKey/ApiHash بالمتصفح، أو MTProto/Bot)\n"
        "• `/connect instagram` | `facebook` | `youtube` | `tiktok` — اختيار أفضل وأسلم أداة لبيئتك\n"
        "• أي منصة أخرى: اكتب اسمها وسأبحث لك عن أخف أداة مفتوحة المصدر مناسبة لجهازك!"
    )

def handle_social_bridge_tool(args, target=None, on_status=None):
    plat = (args.get("platform") or "").strip().lower()
    act = (args.get("action") or "status").strip().lower()
    if act == "env":
        return json.dumps(detect_runtime_env(), ensure_ascii=False, indent=2)
    if act == "guide" or plat in ("instagram", "facebook", "youtube", "tiktok", "all"):
        if plat in ("whatsapp", "wa", "telegram", "tg") and act != "guide":
            pass
        else:
            return social_connect_guide(plat)

    if plat in ("whatsapp", "wa"):
        ok_b, msg_b = ensure_wa_bridge_ready(on_status=on_status)
        if not ok_b:
            return msg_b
        if act in ("setup", "status"):
            _, data = bridge_http_call(WA_BRIDGE_PORT, "/status")
            return json.dumps(data, ensure_ascii=False)
        if act == "pair_code":
            phone = str(args.get("phone") or "").strip()
            _, data = bridge_http_call(WA_BRIDGE_PORT, "/pair", "POST", {"phone": phone})
            return json.dumps(data, ensure_ascii=False)
        if act == "qr":
            st, raw = bridge_http_call(WA_BRIDGE_PORT, "/qr.png")
            if st == 200 and isinstance(raw, (bytes, bytearray)) and target:
                qr_p = os.path.join(FILES_DIR, f"wa_qr_{int(time.time())}.png")
                with open(qr_p, "wb") as f: f.write(raw)
                send_file_msg(target, qr_p, caption="📱 امسح هذا الـ QR Code من واتساب → الأجهزة المرتبطة → ربط جهاز")
                return "✅ تم إرسال صورة QR Code لواتساب في المحادثة."
            return json.dumps(raw, ensure_ascii=False) if isinstance(raw, dict) else "⚠️ QR غير جاهز بعد، جرّب بعد ثانيتين."
        if act == "chats":
            _, data = bridge_http_call(WA_BRIDGE_PORT, f"/chats?limit={int(args.get('limit') or 15)}")
            return json.dumps(data, ensure_ascii=False)
        if act == "messages":
            jid = urllib.parse.quote(str(args.get("to") or ""))
            _, data = bridge_http_call(WA_BRIDGE_PORT, f"/messages?jid={jid}&limit={int(args.get('limit') or 15)}")
            return json.dumps(data, ensure_ascii=False)
        if act == "send":
            _, data = bridge_http_call(WA_BRIDGE_PORT, "/send", "POST", {"to": args.get("to"), "text": args.get("text"), "media_path": args.get("media_path")})
            return json.dumps(data, ensure_ascii=False)
        if act == "logout":
            _, data = bridge_http_call(WA_BRIDGE_PORT, "/logout", "POST", {})
            return json.dumps(data, ensure_ascii=False)

    if plat in ("telegram", "tg"):
        ok_b, msg_b = ensure_tg_web_bridge_ready(on_status=on_status)
        if not ok_b:
            return msg_b
        if act in ("setup", "status"):
            _, data = bridge_http_call(TG_BRIDGE_PORT, "/status")
            return json.dumps(data, ensure_ascii=False)
        if act == "send_code":
            _, data = bridge_http_call(TG_BRIDGE_PORT, "/send_code", "POST", {"phone": args.get("phone")})
            return json.dumps(data, ensure_ascii=False)
        if act == "verify_code":
            _, data = bridge_http_call(TG_BRIDGE_PORT, "/verify_code", "POST", {"code": args.get("code")})
            return json.dumps(data, ensure_ascii=False)
        if act == "verify_2fa":
            _, data = bridge_http_call(TG_BRIDGE_PORT, "/verify_2fa", "POST", {"password": args.get("password")})
            return json.dumps(data, ensure_ascii=False)
        if act == "qr":
            st, raw = bridge_http_call(TG_BRIDGE_PORT, "/qr.png")
            if st == 200 and isinstance(raw, (bytes, bytearray)) and target:
                qr_p = os.path.join(FILES_DIR, f"tg_qr_{int(time.time())}.png")
                with open(qr_p, "wb") as f: f.write(raw)
                send_file_msg(target, qr_p, caption="📱 امسح هذا الـ QR Code من تيليجرام → الإعدادات → الأجهزة → ربط جهاز مكتبي")
                return "✅ تم إرسال صورة QR Code لتيليجرام في المحادثة."
            return "⚠️ تعذر جلب QR Code لتيليجرام."
        if act == "chats":
            _, data = bridge_http_call(TG_BRIDGE_PORT, "/chats")
            return json.dumps(data, ensure_ascii=False)
        if act == "send":
            _, data = bridge_http_call(TG_BRIDGE_PORT, "/send", "POST", {"to": args.get("to"), "text": args.get("text")})
            return json.dumps(data, ensure_ascii=False)

    return social_connect_guide(plat)

def handle_apk_toolchain_tool(args, target=None):
    act = (args.get("action") or "check_env").strip().lower()
    env = detect_runtime_env()
    tc_dir = os.path.join(TOOLCHAINS_DIR, "android")

    if act == "check_env":
        bins = env["bins"]
        light_ready = bins["javac"] and bins["aapt2"] and (bins["dx"] or bins["d8"]) and bins["apksigner"]
        return json.dumps({
            "os": env["os"],
            "arch": env["arch"],
            "ram_mb": env["ram_mb"],
            "free_gb": env["free_gb"],
            "light_pipeline_ready": light_ready,
            "gradle_ready": bins["gradle"] and bins["java"],
            "tools": {k: bins[k] for k in ("java", "javac", "aapt2", "dx", "d8", "apksigner", "gradle", "zip")},
            "recommendation": "light_direct (aapt2+javac+dx+apksigner)" if (env["is_termux"] or env["ram_mb"] < 3000) else "light_direct_or_gradle",
        }, ensure_ascii=False, indent=2)

    if act == "setup_light":
        os.makedirs(tc_dir, exist_ok=True)
        if env["is_termux"]:
            cmd = "pkg install -y openjdk-17 aapt aapt2 dx apksigner zip"
        elif env["pkg_mgr"] == "apt-get":
            cmd = "sudo apt-get update && sudo apt-get install -y openjdk-17-jdk aapt apksigner zip"
        else:
            return f"ثبّت حزم: `openjdk-17`, `aapt2`, `apksigner`, `zip` عبر `{env['pkg_mgr']}`."
        return f"لتجهيز مسار بناء APK الخفيف (~100MB) نفّذ:\n`{cmd}`"

    if act == "init_light_project":
        pdir = os.path.abspath(os.path.expanduser(args.get("project_dir") or os.path.join(PROJECTS_DIR, "android_app")))
        app_name = args.get("app_name") or "MyApp"
        pkg = args.get("package_name") or "com.simplex.myapp"
        pkg_path = pkg.replace(".", "/")
        os.makedirs(os.path.join(pdir, "src", pkg_path), exist_ok=True)
        os.makedirs(os.path.join(pdir, "res", "layout"), exist_ok=True)
        os.makedirs(os.path.join(pdir, "res", "values"), exist_ok=True)
        with open(os.path.join(pdir, "AndroidManifest.xml"), "w", encoding="utf-8") as f:
            f.write(f"""<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="{pkg}">
    <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="34" />
    <application android:label="{app_name}" android:allowBackup="true">
        <activity android:name=".MainActivity" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>""")
        with open(os.path.join(pdir, "res", "layout", "activity_main.xml"), "w", encoding="utf-8") as f:
            f.write("""<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent" android:layout_height="match_parent"
    android:gravity="center" android:orientation="vertical" android:padding="24dp">
    <TextView android:id="@+id/tv" android:layout_width="wrap_content"
        android:layout_height="wrap_content" android:text="Hello from SimpleX Agent!" android:textSize="20sp" />
</LinearLayout>""")
        with open(os.path.join(pdir, "src", pkg_path, "MainActivity.java"), "w", encoding="utf-8") as f:
            f.write(f"""package {pkg};
import android.app.Activity;
import android.os.Bundle;
public class MainActivity extends Activity {{
    @Override protected void onCreate(Bundle savedInstanceState) {{
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);
    }}
}}""")
        return f"✅ تم إنشاء هيكل مشروع أندرويد خفيف في `{pdir}` (حزمة: `{pkg}`)."

    if act == "build_light_apk":
        pdir = os.path.abspath(os.path.expanduser(args.get("project_dir") or os.path.join(PROJECTS_DIR, "android_app")))
        if not os.path.isdir(pdir):
            return f"مجلد المشروع غير موجود: {pdir}"
        bins = env["bins"]
        if not (bins["javac"] and bins["aapt2"] and (bins["dx"] or bins["d8"]) and bins["apksigner"]):
            return handle_apk_toolchain_tool({"action": "setup_light"}, target=target)
        os.makedirs(tc_dir, exist_ok=True)
        android_jar = next((p for p in [
            os.path.join(tc_dir, "android.jar"),
            os.path.expanduser("~/android-sdk/platforms/android-34/android.jar"),
            os.path.expanduser("~/android-sdk/platforms/android-33/android.jar"),
            "/usr/lib/android-sdk/platforms/android-23/android.jar",
        ] if os.path.isfile(p)), "")
        if not android_jar:
            return "⚠️ ملف `android.jar` غير موجود. نزّله إلى `toolchains/android/android.jar` أو ثبّت `platforms;android-34`."
        build_d = os.path.join(pdir, "build")
        obj_d = os.path.join(build_d, "obj")
        gen_d = os.path.join(build_d, "gen")
        res_flat = os.path.join(build_d, "res.zip")
        unsigned_apk = os.path.join(build_d, "app-unsigned.apk")
        signed_apk = os.path.join(build_d, "app-signed.apk")
        shutil.rmtree(build_d, ignore_errors=True)
        os.makedirs(obj_d, exist_ok=True); os.makedirs(gen_d, exist_ok=True)
        try:
            subprocess.run(["aapt2", "compile", "--dir", os.path.join(pdir, "res"), "-o", res_flat], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            subprocess.run(["aapt2", "link", "-o", unsigned_apk, "-I", android_jar, "--manifest", os.path.join(pdir, "AndroidManifest.xml"), "--java", gen_d, res_flat], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            java_files = [os.path.join(r, fn) for d in (os.path.join(pdir, "src"), gen_d) for r, _, fs in os.walk(d) for fn in fs if fn.endswith(".java")]
            subprocess.run(["javac", "-source", "1.8", "-target", "1.8", "-cp", android_jar, "-d", obj_d] + java_files, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            if bins["d8"]:
                cls_files = [os.path.join(r, fn) for r, _, fs in os.walk(obj_d) for fn in fs if fn.endswith(".class")]
                subprocess.run(["d8", "--lib", android_jar, "--output", build_d] + cls_files, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            else:
                subprocess.run(["dx", "--dex", f"--output={os.path.join(build_d, 'classes.dex')}", obj_d], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            subprocess.run(["zip", "-j", unsigned_apk, os.path.join(build_d, "classes.dex")], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            ks = os.path.join(tc_dir, "debug.keystore")
            if not os.path.isfile(ks) and shutil.which("keytool"):
                subprocess.run(["keytool", "-genkeypair", "-v", "-keystore", ks, "-storepass", "android", "-alias", "androiddebugkey", "-keypass", "android", "-keyalg", "RSA", "-keysize", "2048", "-validity", "10000", "-dname", "CN=SimpleXAgent,O=Android,C=US"], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            subprocess.run(["apksigner", "sign", "--ks", ks, "--ks-pass", "pass:android", "--out", signed_apk, unsigned_apk], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            if target:
                send_file_msg(target, signed_apk, caption="📱 تطبيق الأندرويد الموقّع وجاهز للتثبيت (.apk)")
            return f"✅ تم بناء وتوقيع APK بنجاح: `{signed_apk}`"
        except subprocess.CalledProcessError as e:
            err_m = (e.stderr or b"").decode("utf-8", errors="replace")[:500]
            return f"⚠️ فشل بناء APK:\n{err_m}"

    if act == "package_zip":
        pdir = os.path.abspath(os.path.expanduser(args.get("project_dir") or ""))
        if not os.path.isdir(pdir):
            return f"المجلد غير موجود: {pdir}"
        zpath = pdir.rstrip("/") + ".zip"
        with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as zf:
            for cur, _, files in os.walk(pdir):
                for fn in files:
                    fp = os.path.join(cur, fn)
                    zf.write(fp, os.path.relpath(fp, os.path.dirname(pdir)))
        if target:
            send_file_msg(target, zpath, caption="📦 حزمة مشروع الأندرويد (.zip)")
        return f"✅ تم ضغط المشروع في `{zpath}`."

    return "أمر apk_toolchain غير معروف."

def welcome_text(cfg):
    bname = cfg.get("bot_name") or DEFAULT_BOT_NAME
    prov = cfg.get("active_provider")
    prov_str = f"✨ `{prov['name']}` (مع احتياطي Ai H)" if prov else "🔄 `Ai H (Gemma 4)` — جاهز فوراً!"
    role_mode = cfg.get("role_mode", "auto")
    return (
        f"🎉 *أهلاً بك في {bname}!*\n"
        "تم تأمين الاتصال وحذف رابط الدعوة فوراً لضمان خصوصيتك 99.9% 🔒\n\n"
        f"🤖 *المحرك النشط:* {prov_str} | 🎭 *وضع الدور:* `{role_mode}`\n\n"
        "*ما الجديد والمثالي في وكيلك؟*\n"
        "• 🧠 *تكيّف تلقائي حسب تخصصك:* يميّز بين المبرمج (صلاحيات تطوير واختبار ومهام خلفية عليا)، المصمم، والمسوق.\n"
        "• 🛠️ *أدوات برمجية متقدمة:* تعديل جراحي (`edit_file`)، بحث بالمشروع (`grep_search`)، بحث ويب، ومهام خلفية.\n"
        "• 🧩 *قابل للتطوير والتخصيص:* اطلب `/improve` أو أضف مهارات مخصصة عبر `/skills` — وتدوم تعديلاتك حتى بعد إعادة التشغيل!\n\n"
        "*الأوامر السريعة (تعمل دائماً حتى بدون AI):*\n"
        "• `/wa` `/tg` `/connect` — ربط واتساب، تيليجرام، والمنصات عند الطلب\n"
        "• `/apk` — بناء تطبيقات أندرويد (.apk / .zip) بأخف أداة\n"
        "• `/voice` — إعدادات الصوت والرد الصوتي (STT + TTS)\n"
        "• `/role [auto|dev|designer|marketer|general]` — تحديد التخصص والصلاحيات\n"
        "• `/skills` — إدارة المهارات المخصصة الخفيفة\n"
        "• `/projects` `/projects open <id>` `/projects map <id>` — إدارة المشاريع وخريطة التنفيذ\n• `/profile` — ملف متطلباتك وأسلوبك الدائم\n• `/remember <معلومة>` — حفظ حقيقة دائمة في ذاكرة الوكيل\n"
        "• `/tasks` `/speed <id>` `/cancel <id>` — متابعة المهام المتوازية، تسريعها، أو إلغاء أي مهمة\n"
        "• `/jobs` — عرض/إدارة المهام الخلفية\n"
        "• `/usage` — إحصائيات الاستهلاك وزمن الاستجابة\n"
        "• `/add` `/providers` `/model` `/models` — إدارة نماذج AI\n"
        "• `/send` `/files` `/sysinfo` `/exec` — ملفات وأوامر النظام\n"
        "• `/backup` `/restore` `/restoresys` `/update` `/new` `/help`\n\n"
        "أرسل فكرة مشروعك أو ملفاتك الآن! 🚀"
    )

# ==================== الحالة المشتركة والاتصال بـ SimpleX ====================
ws_lock = threading.Lock()
ws_ref = [None]
corr_lock = threading.Lock()
corr_counter = [0]
pending_corrs = {}
state_lock = threading.Lock()
seen_items = collections.deque(maxlen=2000)
seen_set = set()
pending_files = {}
receive_requested = set()
welcomed_contacts = set()
interactive_state = {}
pending_confirmations = {}
chat_cwds = {}
chat_summaries = {}
chat_histories = {}
chat_task_ledgers = {}
update_mode = {"needs_mentions": None}
executor = concurrent.futures.ThreadPoolExecutor(max_workers=24)
uid_holder = {"uid": None}
active_tasks_lock = threading.Lock()
active_tasks = {}
task_seq_counter = [0]

def register_active_task(target, item_id, title, bubble=None):
    with active_tasks_lock:
        task_seq_counter[0] += 1
        tid = f"t{task_seq_counter[0]}"
        task = {
            "id": tid,
            "target": target,
            "item_id": item_id,
            "title": (title or "مهمة")[:45],
            "cancel_event": threading.Event(),
            "speed_event": threading.Event(),
            "bubble": bubble,
            "start_ts": time.time(),
            "status": "running",
        }
        active_tasks[tid] = task
        return task

def unregister_active_task(tid, final_status="done"):
    with active_tasks_lock:
        t = active_tasks.get(tid)
        if t:
            t["status"] = final_status
        if len(active_tasks) > 100:
            done_ids = [k for k, v in active_tasks.items() if v.get("status") != "running"]
            for k in done_ids[:-30]:
                active_tasks.pop(k, None)

def resolve_task_by_id(raw_id, target=None):
    q = (raw_id or "").strip().lower()
    if q and not q.startswith("t") and q.isdigit():
        q = f"t{q}"
    with active_tasks_lock:
        if q and q in active_tasks:
            t = active_tasks[q]
            if target is None or t["target"] == target:
                return t
        running = [t for t in active_tasks.values() if t["status"] == "running" and (target is None or t["target"] == target)]
        if not q and len(running) == 1:
            return running[0]
    return None

def list_running_tasks(target=None):
    with active_tasks_lock:
        return [
            dict(t) for t in active_tasks.values()
            if t["status"] == "running" and (target is None or t["target"] == target)
        ]

def load_histories():
    if os.path.isfile(HIST_FILE):
        try:
            with open(HIST_FILE, "r", encoding="utf-8") as f:
                raw_h = json.load(f)
            if isinstance(raw_h, dict) and "histories" in raw_h:
                h_map = raw_h.get("histories") or {}
                s_map = raw_h.get("summaries") or {}
                l_map = raw_h.get("ledgers") or {}
            else:
                h_map = raw_h or {}
                s_map = {}
                l_map = {}
            for k_str, msgs in h_map.items():
                if ":" in k_str:
                    kind, tid_s = k_str.split(":", 1)
                    tid = int(tid_s) if tid_s.lstrip("-").isdigit() else tid_s
                    chat_histories[(kind, tid)] = msgs
            for k_str, summ in s_map.items():
                if ":" in k_str:
                    kind, tid_s = k_str.split(":", 1)
                    tid = int(tid_s) if tid_s.lstrip("-").isdigit() else tid_s
                    chat_summaries[(kind, tid)] = summ
            for k_str, ldg in l_map.items():
                if ":" in k_str and isinstance(ldg, list):
                    kind, tid_s = k_str.split(":", 1)
                    tid = int(tid_s) if tid_s.lstrip("-").isdigit() else tid_s
                    chat_task_ledgers[(kind, tid)] = ldg[-40:]
        except Exception:
            pass
    if os.path.isfile(CONFIRM_FILE):
        try:
            with open(CONFIRM_FILE, "r", encoding="utf-8") as f:
                raw_c = json.load(f)
            now = time.time()
            for k_str, cv in (raw_c or {}).items():
                if ":" in k_str and isinstance(cv, dict) and float(cv.get("expires") or 0) > now:
                    kind, tid_s = k_str.split(":", 1)
                    tid = int(tid_s) if tid_s.lstrip("-").isdigit() else tid_s
                    pending_confirmations[(kind, tid)] = cv
        except Exception:
            pass

def save_histories():
    try:
        with history_lock:
            ser_h = {f"{k[0]}:{k[1]}": list(v) for k, v in chat_histories.items()}
            ser_s = {f"{k[0]}:{k[1]}": str(v) for k, v in chat_summaries.items() if v}
            ser_l = {f"{k[0]}:{k[1]}": list(v)[-40:] for k, v in chat_task_ledgers.items() if v}
            atomic_write_json(HIST_FILE, {"histories": ser_h, "summaries": ser_s, "ledgers": ser_l}, mode=0o600)
    except Exception:
        pass

def save_confirmations():
    try:
        ser_c = {f"{k[0]}:{k[1]}": v for k, v in pending_confirmations.items() if isinstance(v, dict)}
        atomic_write_json(CONFIRM_FILE, ser_c, mode=0o600)
    except Exception:
        pass

def record_ledger_event(target, entry):
    if not target or not entry:
        return
    with history_lock:
        lst = chat_task_ledgers.setdefault(target, [])
        if not lst or lst[-1] != entry:
            lst.append(entry)
        if len(lst) > 40:
            chat_task_ledgers[target] = lst[-40:]

def mark_seen(item_id):
    if item_id is None:
        return True
    with state_lock:
        if item_id in seen_set:
            return False
        if len(seen_items) == seen_items.maxlen:
            old = seen_items.popleft()
            seen_set.discard(old)
        seen_items.append(item_id)
        seen_set.add(item_id)
        return True

def send_cmd(c, timeout=20):
    with corr_lock:
        corr_counter[0] += 1
        cid = str(corr_counter[0])
        q = queue.Queue(maxsize=1)
        pending_corrs[cid] = q
    try:
        with ws_lock:
            ws = ws_ref[0]
        if not ws:
            return {"type": "disconnected"}
        ws.send({"corrId": cid, "cmd": c})
        try:
            return q.get(timeout=timeout)
        except queue.Empty:
            return {"type": "timeout"}
    finally:
        with corr_lock:
            pending_corrs.pop(cid, None)

def send_cmd_bg(c):
    executor.submit(send_cmd, c, 15)

def send_text_msg(target, text, live=False):
    if not target or not text:
        return None
    prefix = chat_prefix(target)
    flag = " live=on" if live else ""
    p = json.dumps([{"msgContent": {"type": "text", "text": text}}], ensure_ascii=False)
    res = send_cmd(f"/_send {prefix}{flag} json {p}", timeout=20)
    if res.get("type") == "chatCmdError" and live:
        res = send_cmd(f"/_send {prefix} json {p}", timeout=20)
    if res.get("type") == "chatCmdError":
        return None
    items = res.get("chatItems") or []
    if items:
        ci = items[0].get("chatItem") or items[0]
        return (ci.get("meta") or {}).get("itemId")
    return None

def send_long_reply(target, text):
    chunks = smart_split_message(text, MAX_MSG_CHARS)
    last_id = None
    for ch in chunks:
        last_id = send_text_msg(target, ch, live=False)
    return last_id

def delete_msg(target, item_id):
    if not target or item_id is None:
        return False
    prefix = chat_prefix(target)
    res = send_cmd(f"/_delete item {prefix} {item_id}", timeout=10)
    return res.get("type") != "chatCmdError"

def send_file_msg(target, file_path, caption="", media_type=None):
    if not target:
        return False, "وجهة المحادثة غير صالحة."
    abs_path = resolve_file_path(file_path, cwd=get_target_cwd(target))
    if not abs_path:
        return False, f"الملف غير موجود أو فارغ: {file_path}"

    prefix = chat_prefix(target)
    kind = media_type or detect_media_kind(abs_path)

    cap_chunks = smart_split_message(caption, MAX_MSG_CHARS) if caption else [""]
    main_caption = cap_chunks[0]
    extra_captions = cap_chunks[1:]

    if kind == "voice":
        ext = os.path.splitext(abs_path.lower())[1]
        if ext not in (".ogg", ".oga", ".opus", ".m4a"):
            abs_path = convert_audio_for_voice_note(abs_path, preferred_ext=".ogg")
        ainfo = probe_audio_info(abs_path)
        dur = ainfo.get("duration")
        if dur is None:
            dur = max(1.0, os.path.getsize(abs_path) / 4000.0)
        dur_int = int(max(1, round(dur)))
    else:
        dur_int = None

    def build_payload(use_path, k):
        mc = {"type": k, "text": main_caption or ""}
        if k == "voice" and dur_int is not None:
            mc["duration"] = dur_int
        if k == "image":
            try:
                with open(use_path, "rb") as f: raw = f.read()
                mc["image"] = prepare_image_data_url(raw_bytes=raw, filename=use_path, max_bytes=AVATAR_MAX_BYTES)
            except Exception:
                mc["type"] = "file"
        return json.dumps([{"filePath": use_path, "msgContent": mc}], ensure_ascii=False)

    res = send_cmd(f"/_send {prefix} json {build_payload(abs_path, kind)}", timeout=45)
    if res.get("type") != "chatCmdError":
        for ch in extra_captions:
            send_text_msg(target, ch, live=False)
        return True, f"تم إرسال `{os.path.basename(abs_path)}` ({human_size(os.path.getsize(abs_path))}) بنجاح."

    if kind == "voice":
        # جرب التحويل إلى m4a كبديل قبل أي fallback آخر لضمان إرساله كرسالة صوتية لا كمستند
        m4a_path = convert_audio_for_voice_note(abs_path, preferred_ext=".m4a")
        if m4a_path != abs_path:
            res_m4a = send_cmd(f"/_send {prefix} json {build_payload(m4a_path, 'voice')}", timeout=45)
            if res_m4a.get("type") != "chatCmdError":
                for ch in extra_captions:
                    send_text_msg(target, ch, live=False)
                return True, f"تم إرسال `{os.path.basename(m4a_path)}` بنجاح."
        return False, f"تعذر إرسال الرسالة الصوتية عبر SimpleX: {res}"

    if kind != "file":
        res2 = send_cmd(f"/_send {prefix} json {build_payload(abs_path, 'file')}", timeout=45)
        if res2.get("type") != "chatCmdError":
            for ch in extra_captions:
                send_text_msg(target, ch, live=False)
            return True, f"تم إرسال `{os.path.basename(abs_path)}` ({human_size(os.path.getsize(abs_path))}) بنجاح."

    staged_path = os.path.join(FILES_DIR, f"out_{int(time.time())}_{os.path.basename(abs_path)}")
    try:
        if os.path.dirname(abs_path) != os.path.abspath(FILES_DIR):
            shutil.copy2(abs_path, staged_path)
            res3 = send_cmd(f"/_send {prefix} json {build_payload(staged_path, 'file')}", timeout=45)
            if res3.get("type") != "chatCmdError":
                for ch in extra_captions:
                    send_text_msg(target, ch, live=False)
                return True, f"تم إرسال `{os.path.basename(abs_path)}` ({human_size(os.path.getsize(abs_path))}) بنجاح."
    except Exception:
        pass

    res4 = send_cmd(f"/f {prefix} {abs_path}", timeout=45)
    if res4.get("type") not in ("chatCmdError", "timeout", "disconnected"):
        if caption: send_text_msg(target, caption, live=False)
        return True, f"تم إرسال `{os.path.basename(abs_path)}` بنجاح."
    return False, f"تعذر إرسال الملف عبر SimpleX: {res}"

def update_text_msg(target, item_id, text, live=True):
    if not target or item_id is None:
        return False
    prefix = chat_prefix(target)
    flag = " live=on" if live else ""
    def _try(with_mentions):
        upd = {"msgContent": {"type": "text", "text": text}}
        if with_mentions: upd["mentions"] = {}
        return send_cmd(f"/_update item {prefix} {item_id}{flag} json {json.dumps(upd, ensure_ascii=False)}", timeout=15)
    pref = update_mode["needs_mentions"]
    if pref is None:
        res = _try(False)
        if res.get("type") == "chatCmdError":
            res2 = _try(True)
            if res2.get("type") != "chatCmdError":
                update_mode["needs_mentions"] = True
                return True
            return False
        update_mode["needs_mentions"] = False
        return True
    res = _try(pref)
    return res.get("type") != "chatCmdError"

reaction_lock = threading.Lock()
msg_stage_reactions = {}
FINAL_STAGE_EMOJIS = {"✅", "🎉", "😢", "⚠️", "👍", "👌", "🧹", "🛡️"}

def _send_reaction_sync(target, item_id, emoji, add=True):
    if not target or item_id is None or not emoji:
        return
    prefix = chat_prefix(target)
    state = "on" if add else "off"
    payload = json.dumps({"type": "emoji", "emoji": emoji}, ensure_ascii=False)
    send_cmd(f"/_reaction {prefix} {item_id} {state} {payload}", timeout=10)

def react_msg(target, item_id, emoji, add=True):
    if not target or item_id is None or not emoji:
        return
    executor.submit(_send_reaction_sync, target, item_id, emoji, add)

def set_stage_reaction(target, item_id, emoji):
    if not target or item_id is None or not emoji:
        return
    key = (target, item_id)
    with reaction_lock:
        prev = msg_stage_reactions.get(key)
        if prev == emoji:
            return
        if emoji in FINAL_STAGE_EMOJIS:
            msg_stage_reactions.pop(key, None)
        else:
            if len(msg_stage_reactions) > 1000:
                msg_stage_reactions.clear()
            msg_stage_reactions[key] = emoji
    def _apply():
        if prev:
            _send_reaction_sync(target, item_id, prev, add=False)
        _send_reaction_sync(target, item_id, emoji, add=True)
    executor.submit(_apply)

def update_simplex_profile(display_name=None, bio=None, avatar_data_url=None):
    uid = uid_holder.get("uid")
    if uid is None:
        u = send_cmd("/user")
        if u.get("type") == "activeUser":
            uid = u["user"]["userId"]
            uid_holder["uid"] = uid
        else:
            return False, "تعذر قراءة حساب المستخدم النشط"
    u = send_cmd("/user")
    prof = dict((u.get("user") or {}).get("profile") or {})
    if display_name is not None: prof["displayName"] = display_name
    if bio is not None: prof["fullName"] = bio
    if avatar_data_url is not None: prof["image"] = avatar_data_url
    res = send_cmd(f"/_profile {uid} {json.dumps(prof, ensure_ascii=False)}", timeout=20)
    if res.get("type") == "chatCmdError":
        return False, str(res)
    return True, "ok"

def delete_simplex_address_now():
    uid = uid_holder.get("uid")
    if uid is not None:
        send_cmd(f"/_delete_address {uid}", timeout=10)
        st = load_agent_state()
        st["address_deleted"] = True
        save_agent_state(st)
        log("🔒 تم حذف رابط الدعوة من الخادم فور الاتصال الأول.")

def get_target_cwd(target, role="general"):
    c = chat_cwds.get(target)
    if c and os.path.isdir(c):
        return c
    if role == "dev" and os.path.isdir(PROJECTS_DIR):
        return PROJECTS_DIR
    return PROJECTS_DIR if os.path.isdir(PROJECTS_DIR) else (APP_HOME if os.path.isdir(APP_HOME) else os.getcwd())

# ==================== تنفيذ الأدوات (منفصلة في المستوى الأعلى للوضوح والتطوير الذاتي) ====================
def execute_agent_tool(tool_name, args, target=None, role="general", on_status=None):
    name = (tool_name or "").strip().lower()
    args = args if isinstance(args, dict) else {}
    cur_cwd = get_target_cwd(target)
    role_prof = ROLE_PROFILES.get(role, ROLE_PROFILES["general"])

    if name not in role_prof["tools"]:
        return f"الأداة `{name}` غير مفعلة في وضع `{role}` الحالي. (يمكنك تفعيل وضع المطور `/role dev`).", False

    if name == "system_info":
        return collect_device_info(), False

    if name == "list_dir":
        p = str(args.get("path") or cur_cwd).strip()
        if not os.path.isabs(os.path.expanduser(p)):
            p = os.path.join(cur_cwd, p)
        return tool_list_dir(p, max_depth=int(args.get("max_depth") or 2)), False

    if name == "grep_search":
        pat = str(args.get("pattern") or "").strip()
        p = str(args.get("path") or cur_cwd).strip()
        if not os.path.isabs(os.path.expanduser(p)):
            p = os.path.join(cur_cwd, p)
        if not pat:
            return "يجب تحديد عبارة البحث `pattern`.", False
        return tool_grep_search(pat, p), False

    if name == "read_file":
        raw_p = str(args.get("path") or "").strip()
        path = resolve_file_path(raw_p, cwd=cur_cwd) or (os.path.join(cur_cwd, os.path.expanduser(raw_p)) if not os.path.isabs(os.path.expanduser(raw_p)) else os.path.expanduser(raw_p))
        if not path or not os.path.isfile(path):
            return f"الملف غير موجود: {raw_p}", False
        if is_protected_file_path(path) or check_dangerous_intent(path):
            return f"BLOCKED_DANGEROUS:الوصول إلى ملف حساس ({path})", True
        s = int(args.get("start_line") or 1)
        e = int(args.get("end_line") or 220)
        txt, tot = read_numbered_lines(path, s, e)
        return f"({tot} سطر إجمالي)\n{txt[:4500]}", False

    if name == "edit_file":
        raw_p = str(args.get("path") or "").strip()
        path = resolve_file_path(raw_p, cwd=cur_cwd) or (os.path.join(cur_cwd, os.path.expanduser(raw_p)) if not os.path.isabs(os.path.expanduser(raw_p)) else os.path.expanduser(raw_p))
        if not path or not os.path.isfile(path):
            return f"الملف غير موجود: {raw_p}", False
        if is_protected_file_path(path):
            return f"BLOCKED_DANGEROUS:تعديل ملف محمي ({path})", True
        patches = []
        if isinstance(args.get("edits"), list) and args["edits"]:
            for idx_e, item_e in enumerate(args["edits"], 1):
                if isinstance(item_e, dict):
                    patches.append({
                        "summary": f"تعديل #{idx_e}",
                        "search": item_e.get("search"),
                        "replace": item_e.get("replace"),
                        "start_line": item_e.get("start_line"),
                        "end_line": item_e.get("end_line"),
                    })
        elif args.get("start_line") is not None and args.get("end_line") is not None and args.get("replace") is not None:
            patches.append({"summary": "تعديل بالنطاق", "start_line": args.get("start_line"), "end_line": args.get("end_line"), "replace": str(args.get("replace"))})
        elif args.get("search") and args.get("replace") is not None:
            patches.append({"summary": "edit_file", "search": str(args.get("search")), "replace": str(args.get("replace"))})
        if not patches:
            return "يجب توفير `edits` أو `search`/`replace` أو `start_line`/`end_line`.", False
        try:
            applied = apply_surgical_patches(path, patches)
            register_file_in_active_project(path)
            return f"✅ تم تعديل `{os.path.basename(path)}` جراحياً بنجاح ({len(applied)} تعديل، الصياغة سليمة ✅).", False
        except Exception as e:
            return f"⚠️ فشل التعديل الجراحي: {e}", False

    if name == "write_file":
        raw_p = str(args.get("path") or "").strip()
        path = os.path.expanduser(raw_p)
        if path and not os.path.isabs(path):
            path = os.path.join(cur_cwd, path)
        content = str(args.get("content") or "")
        if not path:
            return "المسار غير محدد.", False
        if is_protected_file_path(path):
            return f"BLOCKED_DANGEROUS:كتابة في ملف حساس محمي ({path})", True
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(content)
        register_file_in_active_project(path)
        syn_note = ""
        try:
            quick_validate_file_syntax(path)
        except Exception as syn_e:
            syn_note = f" ⚠️ تحذير صياغة: {syn_e}"
        return f"✅ تمت كتابة {len(content)} حرف في {path} بنجاح.{syn_note}", False

    if name == "run_shell":
        cmd = str(args.get("command") or "").strip()
        ok_run, out, new_cwd = execute_shell_with_cwd(cmd, timeout=role_prof["shell_timeout"], cwd=cur_cwd)
        if new_cwd and target is not None:
            chat_cwds[target] = new_cwd
        if not ok_run and out.startswith("BLOCKED_DANGEROUS:"):
            return out, True
        if new_cwd != cur_cwd:
            out = f"{out}\n[المسار الحالي: {new_cwd}]"
        return out, False

    if name == "start_bg_job":
        if not role_prof["allow_bg_jobs"]:
            return "المهام الخلفية متاحة في وضع المطور (`/role dev`).", False
        cmd = str(args.get("command") or "").strip()
        jname = str(args.get("name") or "bg_task").strip()
        ok_j, msg_j = start_background_job(cmd, name=jname, cwd=cur_cwd, target=target, auto_resume=True)
        if not ok_j and msg_j.startswith("BLOCKED_DANGEROUS:"):
            return msg_j, True
        return msg_j, False

    if name == "job_status":
        return get_background_job_status(args.get("job_id")), False

    if name == "stop_job":
        return stop_background_job(str(args.get("job_id") or "").strip()), False

    if name == "web_search":
        return tool_web_search(str(args.get("query") or ""), max_results=int(args.get("max_results") or 5)), False

    if name == "web_fetch":
        url = str(args.get("url") or "").strip()
        if not url.startswith(("http://", "https://")):
            return "الرابط غير صالح.", False
        status, body = http_request_raw(url, "GET", {"User-Agent": BROWSER_UA}, timeout=20)
        clean = re.sub(r"<(script|style)[^>]*>[\s\S]*?</\1>", " ", body, flags=re.I)
        clean = re.sub(r"<[^>]+>", " ", clean)
        clean = html_mod.unescape(re.sub(r"\s+", " ", clean)).strip()
        return f"HTTP {status}:\n{clean[:4000]}", False

    if name == "send_file":
        if not target:
            return "لا توجد وجهة محادثة نشطة لإرسال الملف.", False
        raw_p = str(args.get("path") or "").strip()
        caption = str(args.get("caption") or "").strip()
        resolved_s = resolve_file_path(raw_p, cwd=cur_cwd) or raw_p
        _, msg_s = send_file_msg(target, resolved_s, caption=caption)
        return msg_s, False

    if name == "send_voice":
        if not target:
            return "لا توجد وجهة محادثة نشطة لإرسال الصوت.", False
        spoken = str(args.get("text") or "").strip()
        if not spoken:
            return "النص الصوتي فارغ.", False
        cfg_v = load_config()
        tts_p = synthesize_tts_audio(spoken, cfg_v, preferred_ext=".ogg")
        if not tts_p:
            return "تعذر توليد الصوت (تأكد من توفر edge-tts أو إعدادات TTS).", False
        ok_v, msg_v = send_file_msg(target, tts_p, caption=spoken, media_type="voice")
        return ("VOICE_SENT_OK" if ok_v else msg_v), False

    if name == "social_bridge":
        return handle_social_bridge_tool(args, target=target, on_status=on_status), False

    if name == "project_manager":
        return handle_project_manager_tool(args, target=target), False

    if name == "update_user_profile":
        uprof = load_user_profile()
        if args.get("profession"): uprof["profession"] = str(args["profession"]).strip()
        if args.get("reply_style"): uprof["reply_style"] = str(args["reply_style"]).strip()
        if args.get("language"): uprof["language"] = str(args["language"]).strip()
        if args.get("add_rule"):
            r_txt = str(args["add_rule"]).strip()
            rules = [x for x in (uprof.get("rules") or []) if x != r_txt]
            rules.append(r_txt)
            uprof["rules"] = rules[-20:]
        if args.get("add_stack"):
            st_txt = str(args["add_stack"]).strip()
            stk = [x for x in (uprof.get("preferred_stack") or []) if x != st_txt]
            stk.append(st_txt)
            uprof["preferred_stack"] = stk[-20:]
        save_user_profile(uprof)
        return f"✅ تم تحديث ملف متطلبات المستخدم الدائم:\n{format_user_profile_prompt(uprof)}", False

    if name == "apk_toolchain":
        return handle_apk_toolchain_tool(args, target=target), False

    return f"أداة غير معروفة: {tool_name}", False

HUMAN_TOOL_LABELS = {
    "system_info": "💻 أقوم بفحص مواصفات جهازك وحالة النظام...",
    "list_dir": "📂 أقوم باستعراض الملفات والمجلدات...",
    "grep_search": "🔎 أقوم بالبحث داخل ملفات المشروع...",
    "read_file": "📖 أقوم بقراءة الملف لفهم تفاصيله...",
    "edit_file": "✏️ أقوم بتعديل الملف وتحديثه...",
    "write_file": "📝 أقوم بإنشاء وحفظ الملف...",
    "run_shell": "⚙️ أقوم بتنفيذ خطوة على النظام...",
    "start_bg_job": "🚀 أقوم بتشغيل المهمة في الخلفية...",
    "job_status": "📊 أقوم بفحص حالة المهام الخلفية...",
    "stop_job": "🛑 أقوم بإيقاف المهمة الخلفية...",
    "web_search": "🌐 أقوم بالبحث في الإنترنت...",
    "web_fetch": "📄 أقوم بقراءة محتوى الصفحة من الإنترنت...",
    "send_file": "📤 أقوم بإرسال الملف إليك الآن...",
    "send_voice": "🎙️ أقوم بتجهيز وتسجيل الرد الصوتي...",
    "social_bridge": "🔗 أقوم بتجهيز ربط المنصة...",
    "apk_toolchain": "📱 أقوم بفحص وتجهيز بناء تطبيق أندرويد...",
}

def _extract_pkg_names(cmd_tail):
    tokens = []
    for tok in shlex.split(cmd_tail, posix=True):
        if tok.startswith("-") or tok in ("install", "add", "i", "-y", "&&", ";", "||"):
            if tok in ("&&", ";", "||"):
                break
            continue
        if "=" in tok and tok.split("=", 1)[0].isupper():
            continue
        tokens.append(tok)
        if len(tokens) >= 4:
            break
    return "، ".join(tokens)

def describe_tool_action(tool_name, args):
    name = (tool_name or "").strip().lower()
    args = args if isinstance(args, dict) else {}

    if name == "run_shell":
        cmd = str(args.get("command") or "").strip()
        first_line = cmd.splitlines()[0].strip() if cmd else ""

        m_pip = re.search(r"(?:pip3?|python3?\s+-m\s+pip)\s+install\s+(.+)", first_line, re.I)
        if m_pip:
            try: pkgs = _extract_pkg_names(m_pip.group(1))
            except Exception: pkgs = m_pip.group(1)[:40]
            if pkgs:
                return f"📦 أقوم بتثبيت مكتبة `{pkgs}` لاستخدامها في تنفيذ طلبك...", "📦"

        m_npm = re.search(r"(?:npm|pnpm|yarn)\s+(?:install|i|add)\s+(.+)", first_line, re.I)
        if m_npm:
            try: pkgs = _extract_pkg_names(m_npm.group(1))
            except Exception: pkgs = m_npm.group(1)[:40]
            if pkgs:
                return f"📦 أقوم بتثبيت حزمة `{pkgs}` لاستخدامها في تجهيز المشروع...", "📦"

        m_sys = re.search(r"(?:pkg|apt-get|apt|brew|dnf|apk)\s+(?:install|add)\s+(.+)", first_line, re.I)
        if m_sys:
            try: pkgs = _extract_pkg_names(m_sys.group(1))
            except Exception: pkgs = m_sys.group(1)[:40]
            if pkgs:
                return f"📦 أقوم بتثبيت أداة `{pkgs}` على النظام لاستخدامها في إتمام المهمة...", "📦"

        if re.search(r"\bgit\s+clone\b", first_line, re.I):
            return "📥 أقوم بتنزيل ملفات المشروع من المستودع...", "📥"
        if re.search(r"\b(pytest|py_compile|unittest|npm\s+test|node\s+--check|bash\s+-n)\b", first_line, re.I):
            return "🧪 أقوم باختبار الكود والتأكد من عمله بدون أخطاء...", "🧪"
        m_run = re.match(r"^(?:python3?|node|bash|sh)\s+([^\s;|&]+)", first_line, re.I)
        if m_run and not m_run.group(1).startswith("-"):
            script_name = os.path.basename(m_run.group(1))
            return f"▶️ أقوم بتشغيل `{script_name}` للتحقق من النتيجة...", "⚙️"
        if re.search(r"\b(curl|wget)\b", first_line, re.I):
            return "⬇️ أقوم بجلب البيانات المطلوبة من الإنترنت...", "⬇️"
        if first_line:
            return f"⚙️ أقوم بتنفيذ خطوة على النظام: `{first_line[:50]}`...", "⚙️"
        return HUMAN_TOOL_LABELS["run_shell"], "⚙️"

    if name == "write_file":
        fname = os.path.basename(str(args.get("path") or "ملف جديد"))
        return f"📝 أقوم بإنشاء وحفظ الملف `{fname}`...", "✍️"
    if name == "edit_file":
        fname = os.path.basename(str(args.get("path") or "الملف"))
        return f"✏️ أقوم بتعديل الملف `{fname}` وتحديث محتواه...", "✍️"
    if name == "read_file":
        fname = os.path.basename(str(args.get("path") or "الملف"))
        return f"📖 أقوم بقراءة الملف `{fname}` لفهم تفاصيله...", "🔎"
    if name == "list_dir":
        raw_p = str(args.get("path") or ".").strip()
        dname = os.path.basename(os.path.abspath(os.path.expanduser(raw_p))) or raw_p
        return f"📂 أقوم باستعراض الملفات والمجلدات داخل `{dname}`...", "🔎"
    if name == "grep_search":
        pat = str(args.get("pattern") or "")[:35]
        return f"🔎 أقوم بالبحث عن `{pat}` داخل ملفات المشروع...", "🔎"
    if name == "web_search":
        q = str(args.get("query") or "")[:55]
        return f"🌐 أقوم بالبحث في الإنترنت عن: `{q}`...", "🌐"
    if name == "web_fetch":
        url = str(args.get("url") or "")
        dom = urllib.parse.urlparse(url).netloc or "الإنترنت"
        return f"📄 أقوم بقراءة محتوى الصفحة من `{dom}`...", "🌐"
    if name == "send_file":
        fname = os.path.basename(str(args.get("path") or "الملف"))
        return f"📤 أقوم بإرسال الملف `{fname}` إليك الآن...", "📤"
    if name == "send_voice":
        return "🎙️ أقوم بتسجيل وإرسال الرد الصوتي لك الآن...", "🎙️"
    if name == "start_bg_job":
        jname = str(args.get("name") or "المهمة")
        return f"🚀 أقوم بتشغيل `{jname}` في الخلفية...", "🚀"
    if name == "job_status":
        return "📊 أقوم بفحص حالة المهام التي تعمل في الخلفية...", "🔎"
    if name == "stop_job":
        return "🛑 أقوم بإيقاف المهمة الخلفية...", "🛑"
    if name == "system_info":
        return "💻 أقوم بفحص مواصفات جهازك وحالة النظام...", "🔎"
    if name == "social_bridge":
        plat = str(args.get("platform") or "المنصة")
        return f"🔗 أقوم بتجهيز والتعامل مع ربط `{plat}`...", "🔗"
    if name == "project_manager":
        p_act = str(args.get("action") or "list").lower()
        return f"🗂️ أقوم بإدارة خريطة المشروع ({p_act})...", "🗂️"
    if name == "update_user_profile":
        return "👤 أقوم بحفظ تفضيلاتك الدائمة في ملف المستخدم...", "👤"
    if name == "apk_toolchain":
        act_map = {
            "check_env": "فحص بيئة بناء تطبيقات أندرويد على جهازك",
            "setup_light": "تجهيز أدوات بناء تطبيقات أندرويد",
            "init_light_project": "إنشاء هيكل مشروع تطبيق الأندرويد",
            "build_light_apk": "بناء وتوقيع ملف التطبيق (APK)",
            "package_zip": "ضغط مشروع الأندرويد في ملف ZIP",
        }
        act_desc = act_map.get(str(args.get("action") or "").lower(), "تجهيز مشروع أندرويد")
        return f"📱 أقوم بـ {act_desc}...", "📱"

    return HUMAN_TOOL_LABELS.get(name, "⚙️ أقوم بالعمل على طلبك..."), "⚙️"

# ==================== فقاعة التفاعل الحية ====================
class LiveBubble:
    def __init__(self, target, header="⏳ *أعمل على طلبك الآن...*", lazy=False):
        self.target = target
        self.header = header
        self.lazy = lazy
        self.msg_id = None
        self.lock = threading.Lock()
        self.last_text = ""
        self.last_ts = 0.0
        self.can_update = True
        self.streaming_started = False
        self.steps = []

    def _ensure_started_locked(self, text):
        if self.msg_id is None and self.can_update:
            self.msg_id = send_text_msg(self.target, text, live=True)
            self.last_text = text
            self.last_ts = time.time()
            self.can_update = self.msg_id is not None

    def _render_steps_locked(self):
        visible = self.steps[-6:]
        lines = [self.header]
        for txt, done in visible:
            lines.append(f"✅ {txt}" if done else txt)
        return "\n".join(lines)

    def start(self, initial_step=None):
        text = initial_step or self.header
        with self.lock:
            if initial_step:
                self.steps = [(initial_step, False)]
                text = self._render_steps_locked()
            if self.lazy:
                return
            self._ensure_started_locked(text)

    def discard(self):
        with self.lock:
            if self.msg_id is not None:
                delete_msg(self.target, self.msg_id)
                self.msg_id = None
                self.can_update = False

    def push_step(self, label, mark_prev_done=True):
        if not label:
            return
        with self.lock:
            if mark_prev_done and self.steps:
                self.steps = [(t, True) for t, _ in self.steps]
            if not self.steps or self.steps[-1][0] != label:
                self.steps.append((label, False))
            else:
                self.steps[-1] = (label, False)
            rendered = self._render_steps_locked()
            self._flush_locked(rendered, force=True)

    def mark_last_done(self, suffix=""):
        with self.lock:
            if self.steps:
                t, _ = self.steps[-1]
                self.steps[-1] = (f"{t} {suffix}".strip() if suffix else t, True)
                self._flush_locked(self._render_steps_locked(), force=True)

    def set_status(self, text, force=False):
        if not text:
            return
        with self.lock:
            self._flush_locked(text, force=force)

    def _flush_locked(self, text, force=False):
        if not self.can_update or text == self.last_text:
            return
        if self.msg_id is None:
            if self.lazy:
                return
            self._ensure_started_locked(text)
            return
        now = time.time()
        if not force and (now - self.last_ts < 0.65):
            return
        if update_text_msg(self.target, self.msg_id, text, live=True):
            self.last_text = text
            self.last_ts = now

    def stream_partial(self, partial_text):
        if not partial_text:
            return
        m_tag = TOOL_TAG_PREFIX_RE.search(partial_text)
        clean_part = partial_text[:m_tag.start()].strip() if m_tag else partial_text
        if not clean_part:
            return
        display = clean_part[:MAX_MSG_CHARS - 20] + " ▍"
        with self.lock:
            if not self.can_update:
                return
            if self.msg_id is None:
                self._ensure_started_locked(display)
                self.streaming_started = True
                return
            now = time.time()
            if (now - self.last_ts < STREAM_EDIT_INTERVAL) and (len(partial_text) - len(self.last_text) < 80):
                return
            self.streaming_started = True
            if update_text_msg(self.target, self.msg_id, display, live=True):
                self.last_text = display
                self.last_ts = now

    def finish(self, final_text):
        chunks = smart_split_message(final_text, MAX_MSG_CHARS)
        first = chunks[0]
        with self.lock:
            if self.msg_id is not None and self.can_update:
                if update_text_msg(self.target, self.msg_id, first, live=False):
                    for extra in chunks[1:]:
                        send_text_msg(self.target, extra, live=False)
                    return
            for ch in chunks:
                send_text_msg(self.target, ch, live=False)

# ==================== استدعاء الذكاء الاصطناعي (الأساسي + الاحتياطي + تتبع الاستهلاك) ====================
def invoke_ai_unified(messages, cfg, bubble=None, need_vision=False, system_prompt=None, max_tokens=4096, allow_stream=True, allowed_tools=None, role="general"):
    prov = cfg.get("active_provider")
    use_native_tools = bool(prov and prov.get("api_key") and prov.get("type") in ("openai", "anthropic", "gemini") and allowed_tools)
    sys_p = system_prompt if system_prompt is not None else build_system_prompt(cfg, role=role, with_tools=bool(allowed_tools), use_xml_tools=(not use_native_tools))
    in_chars = sum(len(str(m.get("content") or "")) for m in messages) + len(sys_p)

    if prov and prov.get("api_key"):
        if bubble:
            bubble.set_status("💭 جارٍ التفكير وتجهيز الرد...")
        t0 = time.time()
        try:
            def _on_delta(partial):
                if bubble and allow_stream:
                    bubble.stream_partial(partial)
            reply, native_calls = call_custom_provider(
                prov, messages, system_prompt=sys_p,
                on_delta=_on_delta if allow_stream else None,
                max_tokens=max_tokens,
                allowed_tools=(allowed_tools if use_native_tools else None),
            )
            record_usage(prov["name"], (time.time() - t0) * 1000, in_chars, len(reply), ok=True)
            return reply, native_calls, prov["name"], ""
        except Exception as e:
            record_usage(prov["name"], (time.time() - t0) * 1000, in_chars, 0, ok=False)
            err_txt = str(e)
            log(f"⚠️ فشل المزود الأساسي ({prov['name']}): {err_txt} — التحويل إلى Ai H")
            fallback_notice = ""
    else:
        fallback_notice = ""

    # Fallback: Ai H uses XML tools
    if use_native_tools and system_prompt is None:
        sys_p = build_system_prompt(cfg, role=role, with_tools=bool(allowed_tools), use_xml_tools=True)

    model_list = build_gemma4_trial_list(need_vision)
    if not model_list:
        with cache_lock:
            last_err = model_cache.get("err") or ""
        raise AIError(
            f"تعذر جلب نماذج Ai H الاحتياطية: {last_err}" if last_err else "لا توجد نماذج Gemma 4 متاحة حالياً في الطابور.",
            hint="تحقق من اتصال الإنترنت أو أضف مزوداً خاصاً عبر `/add`."
        )

    horde_msgs = ([{"role": "system", "content": sys_p}] if sys_p else []) + messages
    def on_attempt(idx, total, model_name):
        if bubble: bubble.set_status("💭 جارٍ التفكير وتجهيز الرد...", force=(idx == 1))
    def on_queue(model_name, qpos, wsec):
        if bubble:
            wt = f" (حوالي {wsec} ثانية)" if wsec else ""
            bubble.set_status(f"⏳ الدور في الانتظار{wt}، لحظات وأرد عليك...")
    def on_delta(partial):
        if bubble and allow_stream: bubble.stream_partial(partial)

    t0 = time.time()
    reply, used_model = try_all_gemma4(horde_msgs, model_list, on_attempt=on_attempt, on_queue=on_queue, on_delta=on_delta if allow_stream else None, max_tokens=min(max_tokens, 2048))
    record_usage(f"Ai H ({short_name(used_model)})", (time.time() - t0) * 1000, in_chars, len(reply), ok=True)
    return reply, [], f"Ai H • {short_name(used_model)}", fallback_notice

# ==================== معالج التطوير الذاتي الجراحي الموثوق ====================
IMPROVE_INTENT_RE = re.compile(
    r"(^/improve\b|^/evolve\b|طور نفسك|طوّر نفسك|حسن نفسك|حسّن نفسك|عدل نفسك|عدّل نفسك|"
    r"أضف ميزة|اضف ميزة|أضف لنفسك|اضف لنفسك|تطوير ذاتي|حدث كودك|حدّث كودك|improve yourself|upgrade yourself|add feature)",
    re.I,
)

def handle_self_improve(target, item_id, request_text):
    set_stage_reaction(target, item_id, "⏳")
    bubble = LiveBubble(target, header="🧩 *التطوير الذاتي الجراحي قيد التنفيذ...*")
    bubble.start("تحليل خريطة الدوال واستخراج المقاطع ذات الصلة...")

    cfg = load_config()
    try:
        outline, total_lines = build_code_outline(__file__)
        symbols_ctx = get_ast_symbol_code(__file__, {
            "ROLE_PROFILES", "TOOL_DEFS", "execute_agent_tool",
            "handle_bot_command", "run_ai_job", "welcome_text",
        })
        head_txt, _ = read_numbered_lines(__file__, 1, 120)

        improve_prompt = (
            "أنت مهندس تطوير ذاتي جراحي للوكيل `simplex_agent.py`.\n"
            "المطلوب: تنفيذ طلب المستخدم بتعديل الأسطر المطلوبة فقط بدقة متناهية.\n"
            "إذا أضفت أداة جديدة: أضفها في `TOOL_DEFS`، وفي `ROLE_PROFILES` المناسبة، وفي `execute_agent_tool`.\n\n"
            "قواعد الصيغة (التزم بها حرفياً ولا تستخدم JSON):\n"
            "<EXPLANATION>شرح مختصر وواضح بالعربية للمستخدم</EXPLANATION>\n"
            "<DANGEROUS>false</DANGEROUS>\n"
            "<PATCH summary=\"وصف التعديل\">\n"
            "<SEARCH>\n"
            "النص الأصلي المطابق حرفياً بدون أرقام الأسطر\n"
            "</SEARCH>\n"
            "<REPLACE>\n"
            "النص الجديد البديل\n"
            "</REPLACE>\n"
            "</PATCH>\n\n"
            "قواعد أمان:\n"
            "1) لا تضع أرقام الأسطر داخل <SEARCH> أو <REPLACE>.\n"
            "2) تأكد أن <SEARCH> مطابق حرفياً وفريد في الملف.\n"
            "3) لا تحذف حماية الأوامر الخطيرة (`check_dangerous_intent`) أو قفل المالك (`owner_contact_id`).\n\n"
            f"طلب المستخدم: {request_text}\n\n"
            f"--- خريطة الدوال ({total_lines} سطر) ---\n{outline}\n\n"
            f"--- بداية الملف ---\n{head_txt}\n\n"
            f"--- الدوال الرئيسية المعنية بالتطوير ---\n{symbols_ctx}"
        )

        set_stage_reaction(target, item_id, "🤔")
        bubble.push_step("تصميم التعديل الجراحي عبر الذكاء الاصطناعي...")
        raw_reply, _, _, _ = invoke_ai_unified(
            [{"role": "user", "content": improve_prompt}],
            cfg, bubble=None,
            system_prompt="أنت مهندس برمجيات خبير تُرجع التعديلات بصيغة <EXPLANATION> و<PATCH><SEARCH>...</SEARCH><REPLACE>...</REPLACE></PATCH> فقط.",
            max_tokens=4096, allow_stream=False,
        )

        bubble.push_step("تحليل خطة التعديل وفحص الأمان...")
        plan = parse_patch_plan(raw_reply)
        patches = plan.get("patches") or []
        explanation = plan.get("explanation") or "تم تطبيق التحسين المطلوب."

        if not patches:
            bubble.finish(f"💡 {explanation}\n\n_(لم يلزم تعديل أي سطر برمجي.)_")
            set_stage_reaction(target, item_id, "✅")
            return

        combined_new = "\n".join((p.get("replace") or "") for p in patches)
        if plan.get("dangerous") or check_dangerous_intent(combined_new):
            code = str(random.randint(1000, 9999))
            pending_confirmations[target] = {
                "code": code, "type": "self_improve", "expires": time.time() + 90,
                "payload": {"patches": patches, "explanation": explanation},
            }
            bubble.finish(
                f"⚠️ *تنبيه أمان قبل التعديل الذاتي!*\n"
                f"• *التغيير المقترح:* {explanation}\n\n"
                f"للتأكيد بوعي أرسل: `تأكيد {code}`\nأو `/cancel` للإلغاء."
            )
            set_stage_reaction(target, item_id, "🛡️")
            return

        # حفظ نسخة أمان سريعة قبل التطوير
        os.makedirs(BACKUP_DIR, exist_ok=True)
        shutil.copy2(__file__, os.path.join(BACKUP_DIR, "pre_improve_latest.py"))

        set_stage_reaction(target, item_id, "✍️")
        bubble.push_step("تطبيق التعديل الجراحي والتحقق من صحة البناء...")
        try:
            applied = apply_surgical_patches(__file__, patches)
        except Exception as patch_err:
            bubble.push_step("إعادة ضبط مطابقة الأسطر تلقائياً...")
            fix_prompt = f"فشل تطبيق التعديل بسبب: {patch_err}\nأعد إرسال <PATCH> فقط بحيث يكون <SEARCH> مطابقاً حرفياً للنص."
            raw_retry, _, _, _ = invoke_ai_unified(
                [{"role": "user", "content": improve_prompt}, {"role": "assistant", "content": raw_reply}, {"role": "user", "content": fix_prompt}],
                cfg, bubble=None,
                system_prompt="أنت مهندس برمجيات خبير تُرجع <PATCH><SEARCH>...</SEARCH><REPLACE>...</REPLACE></PATCH> بدقة حرفية.",
                max_tokens=4096, allow_stream=False,
            )
            plan2 = parse_patch_plan(raw_retry)
            applied = apply_surgical_patches(__file__, plan2.get("patches") or [])

        # وضع علامة التطوير الذاتي حتى لا يمسحه SimpleXAgent.sh عند restart
        with open(SELF_IMPROVED_FLAG, "w", encoding="utf-8") as ff:
            ff.write(time.strftime("%Y-%m-%d %H:%M:%S"))

        summary_bullets = "\n".join(f"• {a}" for a in applied)
        bubble.finish(
            f"🎉 *تم تطوير الوكيل بنجاح!*\n\n"
            f"✨ *ما الجديد؟*\n{explanation}\n\n"
            f"🔧 *التعديلات المطبقة ({len(applied)}):*\n{summary_bullets}\n\n"
            f"🔄 _أعيد تشغيل نفسي الآن لتفعيل التحديث فوراً (ومحفوظ ضد إعادة التشغيل)..._ ⚡"
        )
        save_pending_restart_notify(target, bubble.msg_id, kind="improve")
        set_stage_reaction(target, item_id, "🎉")
        time.sleep(1.0)
        save_histories()
        os.execv(sys.executable, [sys.executable] + sys.argv)
    except Exception as e:
        bubble.finish(format_user_error("تعذر إتمام التطوير الذاتي", e))
        set_stage_reaction(target, item_id, "😢")

# ==================== معالج الأوامر الرئيسية ====================
def test_and_save_provider(target, item_id, prov, bubble=None):
    set_stage_reaction(target, item_id, "⏳")
    if bubble is None:
        bubble = LiveBubble(target, header="⏳ *جارٍ ربط واختبار المزود...*")
        bubble.start(f"اختبار الاتصال بـ `{prov['name']}`...")
    else:
        bubble.push_step(f"اختبار الاتصال بـ `{prov['name']}`...")
    try:
        reply, ms = test_provider(prov)
        cfg = load_config()
        cfg["active_provider"] = prov
        saved = [p for p in (cfg.get("saved_providers") or []) if p.get("name") != prov["name"]]
        saved.insert(0, prov)
        cfg["saved_providers"] = saved[:30]
        save_config(cfg)
        bubble.finish(
            f"🎉 *تم ربط واختبار المزود بنجاح!*\n\n"
            f"• 🤖 *المزود:* `{prov['name']}`\n"
            f"• 🌐 *الواجهة:* `{prov['type']}` (Native Tools مفعّل ⚡)\n"
            f"• ⚡ *زمن الاستجابة:* `{ms} ms`\n"
            f"• 💬 *رد الاختبار:* `{reply[:80]}`"
        )
        set_stage_reaction(target, item_id, "🎉")
    except Exception as e:
        bubble.finish(format_user_error("فشل اختبار المزود — لم يتم حفظه", e))
        set_stage_reaction(target, item_id, "😢")

def handle_interactive_followup(target, item_id, text, image_bytes=None, filename="", inline_data_url=None):
    st = interactive_state.get(target)
    if not st:
        return False
    if text.strip().lower() in ("/cancel", "الغاء", "إلغاء"):
        interactive_state.pop(target, None)
        set_stage_reaction(target, item_id, "👌")
        send_text_msg(target, "👌 تم إلغاء العملية الحالية.", live=False)
        return True

    mode = st.get("mode")
    if mode == "awaiting_avatar":
        if image_bytes is None and inline_data_url is None:
            send_text_msg(target, "🖼️ أرسل الآن *صورة* لتعيينها صورةً للوكيل (أو `/cancel` للإلغاء).", live=False)
            return True
        interactive_state.pop(target, None)
        set_stage_reaction(target, item_id, "⏳")
        bubble = LiveBubble(target, header="⏳ *جارٍ تحديث صورة الوكيل...*")
        bubble.start("تجهيز الصورة وضغطها لتناسب SimpleX...")
        try:
            avatar_url = prepare_image_data_url(raw_bytes=image_bytes, filename=filename, data_url=inline_data_url, max_bytes=AVATAR_MAX_BYTES)
            ok_p, err_p = update_simplex_profile(avatar_data_url=avatar_url)
            if not ok_p: raise RuntimeError(err_p)
            cfg = load_config(); cfg["bot_avatar"] = avatar_url; save_config(cfg)
            bubble.finish("🤩 *تم تغيير صورة الوكيل في SimpleX Chat بنجاح!* ✨")
            react_msg(target, item_id, "🤩", add=True)
        except Exception as e:
            bubble.finish(format_user_error("تعذر تحديث الصورة", e))
        return True

    if mode == "awaiting_bio":
        new_bio = text.strip()
        if not new_bio:
            send_text_msg(target, "📝 أرسل الآن *الوصف الجديد* للوكيل (أو `/cancel` للإلغاء).", live=False)
            return True
        interactive_state.pop(target, None)
        set_stage_reaction(target, item_id, "⏳")
        bubble = LiveBubble(target, header="⏳ *جارٍ تحديث وصف الوكيل...*")
        bubble.start("تحديث الوصف في SimpleX Chat...")
        ok_p, err_p = update_simplex_profile(bio=new_bio)
        if not ok_p:
            bubble.finish(format_user_error("تعذر تحديث الوصف", RuntimeError(err_p)))
            return True
        cfg = load_config(); cfg["bot_bio"] = new_bio; save_config(cfg)
        bubble.finish(f"🎉 *تم تحديث وصف الوكيل بنجاح!*\n• 📝 *الوصف الجديد:* {new_bio}")
        react_msg(target, item_id, "✅", add=True)
        return True

    if mode == "add_wizard":
        step = st.get("step"); data = st.get("data", {}); t = text.strip()
        if step == "choose":
            if "curl " in t.lower():
                interactive_state.pop(target, None)
                try: test_and_save_provider(target, item_id, parse_curl_command(t))
                except Exception as e: send_text_msg(target, format_user_error("خطأ في تحليل curl", e), live=False)
                return True
            ptype = {"1": "openai", "2": "anthropic", "3": "gemini", "4": "custom", "openai": "openai", "anthropic": "anthropic", "gemini": "gemini", "custom": "custom"}.get(t.lower())
            if not ptype:
                send_text_msg(target, "اختر رقماً من 1 إلى 4، أو الصق كود `curl` مباشرة (أو `/cancel`):", live=False)
                return True
            data["type"] = ptype
            defaults = {
                "openai": "https://api.openai.com/v1/chat/completions",
                "anthropic": "https://api.anthropic.com/v1/messages",
                "gemini": "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent",
            }
            st["step"] = "endpoint"
            if ptype in defaults:
                data["default_ep"] = defaults[ptype]
                send_text_msg(target, f"🌐 أرسل رابط **Endpoint** (أو أرسل `افتراضي` لاستخدام:\n`{defaults[ptype]}`):", live=False)
            else:
                send_text_msg(target, "🌐 أرسل رابط **Endpoint** الكامل:", live=False)
            return True
        if step == "endpoint":
            data["endpoint"] = data["default_ep"] if (t in ("افتراضي", "default", "-") and data.get("default_ep")) else t
            st["step"] = "apikey"
            send_text_msg(target, "🔑 أرسل الآن مفتاح **ApiKey** الخاص بك:", live=False)
            return True
        if step == "apikey":
            if len(t) < 6:
                send_text_msg(target, "⚠️ مفتاح ApiKey قصير جداً. أرسله مرة أخرى:", live=False)
                return True
            data["api_key"] = t; st["step"] = "model"
            send_text_msg(target, "🤖 أرسل اسم **النموذج** (مثلاً `gpt-4o-mini` أو `claude-3-5-sonnet-latest` أو `gemini-2.5-flash`) أو `افتراضي`:", live=False)
            return True
        if step == "model":
            interactive_state.pop(target, None)
            def_models = {"openai": "gpt-4o-mini", "anthropic": "claude-3-5-sonnet-latest", "gemini": "gemini-2.5-flash", "custom": "default"}
            model = def_models.get(data["type"], "default") if t in ("افتراضي", "default", "-") else t
            prov = {"type": data["type"], "name": f"{data['type'].upper()} ({model})", "endpoint": data["endpoint"], "api_key": data["api_key"], "model": model, "headers": {}}
            test_and_save_provider(target, item_id, prov)
            return True
    if mode == "voice_wizard":
        step = st.get("step"); data = st.get("data", {}); t = text.strip()
        cfg = load_config()
        vcfg = dict(cfg.get("voice") or {})
        if step == "choose":
            if "curl " in t.lower():
                interactive_state.pop(target, None)
                try:
                    p = parse_curl_command(t)
                    vcfg.update({"stt_provider": "custom", "stt_api_key": p["api_key"], "stt_endpoint": p["endpoint"], "stt_model": p.get("model") or "whisper-1", "stt_headers": p.get("headers") or {}})
                    cfg["voice"] = vcfg; save_config(cfg)
                    send_text_msg(target, f"✅ تم ربط Custom STT بنجاح (`{p['endpoint']}`)!", live=False)
                except Exception as e:
                    send_text_msg(target, format_user_error("خطأ في تحليل curl للصوت", e), live=False)
                return True
            pmap = {"1": "gemini", "2": "groq", "3": "openai", "4": "custom", "5": "tts_menu", "gemini": "gemini", "groq": "groq", "openai": "openai", "custom": "custom"}
            ch = pmap.get(t.lower())
            if not ch:
                send_text_msg(target, "اختر رقماً من 1 إلى 5، أو الصق كود `curl` (أو `/cancel`):", live=False)
                return True
            if ch == "tts_menu":
                st["step"] = "tts_choose"
                send_text_msg(target, "🔊 *إعدادات النطق (TTS) والرد الصوتي:*\n1️⃣ تفعيل `edge-tts` المجاني (افتراضي)\n2️⃣ إيقاف الرد الصوتي (نص فقط)\n3️⃣ الرد بالصوت دائماً على كل الرسائل", live=False)
                return True
            data["stt_provider"] = ch
            if ch == "custom":
                st["step"] = "custom_ep"
                send_text_msg(target, "🌐 أرسل رابط **Custom STT Endpoint** (متوافق مع `/audio/transcriptions`):", live=False)
            else:
                st["step"] = "apikey"
                send_text_msg(target, f"🔑 أرسل مفتاح **API Key** لـ `{ch}`:", live=False)
            return True
        if step == "tts_choose":
            interactive_state.pop(target, None)
            if t == "1":
                vcfg["tts_provider"] = "edge"; vcfg["tts_reply_mode"] = "auto"
            elif t == "2":
                vcfg["tts_provider"] = "off"; vcfg["tts_reply_mode"] = "never"
            elif t == "3":
                vcfg["tts_provider"] = "edge"; vcfg["tts_reply_mode"] = "always"
            cfg["voice"] = vcfg; save_config(cfg)
            send_text_msg(target, f"✅ تم تحديث إعدادات النطق: `{vcfg['tts_provider']}` | الوضع: `{vcfg['tts_reply_mode']}`", live=False)
            return True
        if step == "custom_ep":
            data["stt_endpoint"] = t; st["step"] = "apikey"
            send_text_msg(target, "🔑 أرسل مفتاح **API Key** للرابط المخصص:", live=False)
            return True
        if step == "apikey":
            set_stage_reaction(target, item_id, "⏳")
            interactive_state.pop(target, None)
            sp = data["stt_provider"]
            vcfg["stt_provider"] = sp
            vcfg["stt_api_key"] = t
            if data.get("stt_endpoint"): vcfg["stt_endpoint"] = data["stt_endpoint"]
            chosen_m = {"gemini": "gemini-2.5-flash", "groq": "whisper-large-v3-turbo", "openai": "whisper-1"}.get(sp, "whisper-1")
            try:
                cands = discover_stt_models(sp, t, vcfg.get("stt_endpoint") or "")
                if cands:
                    chosen_m = cands[0]
            except AIError as e:
                send_text_msg(target, format_user_error("فشل التحقق من مفتاح الصوت", e), live=False)
                return True
            vcfg["stt_model"] = chosen_m
            cfg["voice"] = vcfg; save_config(cfg)
            set_stage_reaction(target, item_id, "🎉")
            send_text_msg(target, f"🎉 تم ربط الصوت بنجاح عبر `{sp}` (`{chosen_m}`)! جرّب إرسال رسالة صوتية الآن 🎙️", live=False)
            return True

    if mode == "wa_wizard":
        step = st.get("step"); t = text.strip()
        if step == "choose":
            if t in ("2", "qr", "QR"):
                interactive_state.pop(target, None)
                set_stage_reaction(target, item_id, "⏳")
                bubble = LiveBubble(target, header="📱 *جارٍ تجهيز QR Code لواتساب...*")
                bubble.start("تشغيل جسر واتساب الخفيف (Baileys)...")
                ok_b, msg_b = ensure_wa_bridge_ready(on_status=bubble.push_step)
                if not ok_b:
                    bubble.finish(msg_b); return True
                for _ in range(10):
                    try:
                        _, st_d = bridge_http_call(WA_BRIDGE_PORT, "/status")
                        if st_d.get("connected"):
                            bubble.finish("✅ *واتساب مربوط بالفعل!* يمكنك الآن سؤالي عن رسائلك أو إرسال رسالة."); return True
                        if st_d.get("qr_ready"):
                            st_c, raw = bridge_http_call(WA_BRIDGE_PORT, "/qr.png")
                            if st_c == 200 and isinstance(raw, (bytes, bytearray)):
                                qrp = os.path.join(FILES_DIR, f"wa_qr_{int(time.time())}.png")
                                with open(qrp, "wb") as f: f.write(raw)
                                bubble.discard()
                                send_file_msg(target, qrp, caption="📱 امسح هذا الـ QR Code من واتساب ← الأجهزة المرتبطة ← ربط جهاز")
                                return True
                    except Exception:
                        pass
                    time.sleep(1.2)
                bubble.finish("⚠️ لم يجهز الـ QR بعد. أعد إرسال `/wa qr` بعد لحظات.")
                return True
            phone = re.sub(r"\D", "", t)
            if len(phone) < 8:
                send_text_msg(target, "⚠️ أرسل رقمك مع رمز الدولة (أرقام فقط، مثل `96777xxxxxxx`) أو أرسل `2` لـ QR Code:", live=False)
                return True
            interactive_state.pop(target, None)
            set_stage_reaction(target, item_id, "⏳")
            bubble = LiveBubble(target, header="📱 *جارٍ استخراج كود ربط واتساب...*")
            bubble.start("تشغيل جسر واتساب الخفيف وطلب كود الاقتران...")
            ok_b, msg_b = ensure_wa_bridge_ready(on_status=bubble.push_step)
            if not ok_b:
                bubble.finish(msg_b); return True
            time.sleep(1.5)
            try:
                _, res = bridge_http_call(WA_BRIDGE_PORT, "/pair", "POST", {"phone": phone})
                if res.get("ok") and res.get("code"):
                    bubble.finish(
                        f"🔑 *كود ربط واتساب الخاص بك:* `{res['code']}`\n\n"
                        "افتح واتساب على هاتفك ← *الأجهزة المرتبطة* ← *ربط جهاز* ← *الربط برقم الهاتف* وأدخل الكود.\n"
                        "بعدها أرسل `/wa status` أو اطلب مني قراءة رسائلك!"
                    )
                else:
                    bubble.finish(f"⚠️ تعذر توليد كود الاقتران: {res.get('error', res)}\n💡 _يمكنك المحاولة عبر QR Code بإرسال `/wa qr`_")
            except Exception as e:
                bubble.finish(format_user_error("تعذر ربط واتساب", e))
            return True

    if mode == "tg_wizard":
        step = st.get("step"); t = text.strip()
        if step == "choose":
            if t == "2":
                interactive_state.pop(target, None)
                set_stage_reaction(target, item_id, "⏳")
                bubble = LiveBubble(target, header="✈️ *جارٍ تجهيز QR Code لتيليجرام...*")
                bubble.start("تشغيل Telegram Web (بدون ApiKey/ApiHash)...")
                ok_b, msg_b = ensure_tg_web_bridge_ready(on_status=bubble.push_step)
                if not ok_b:
                    bubble.finish(msg_b); return True
                try:
                    st_c, raw = bridge_http_call(TG_BRIDGE_PORT, "/qr.png")
                    if st_c == 200 and isinstance(raw, (bytes, bytearray)):
                        qrp = os.path.join(FILES_DIR, f"tg_qr_{int(time.time())}.png")
                        with open(qrp, "wb") as f: f.write(raw)
                        bubble.discard()
                        send_file_msg(target, qrp, caption="📱 امسح هذا الـ QR Code من تيليجرام ← الإعدادات ← الأجهزة ← ربط جهاز مكتبي")
                        return True
                except Exception as e:
                    bubble.finish(format_user_error("تعذر جلب QR تيليجرام", e))
                return True
            if t == "1":
                st["step"] = "phone"
                send_text_msg(target, "📞 أرسل رقم هاتفك في تيليجرام مع رمز الدولة (مثل `+96777xxxxxxx`):", live=False)
                return True
            send_text_msg(target, "اختر `1` (برقم الهاتف) أو `2` (QR Code) أو `/cancel`:", live=False)
            return True
        if step == "phone":
            set_stage_reaction(target, item_id, "⏳")
            bubble = LiveBubble(target, header="✈️ *جارٍ إرسال كود التحقق لتيليجرام...*")
            bubble.start("فتح جلسة Telegram Web وإدخال الرقم...")
            ok_b, msg_b = ensure_tg_web_bridge_ready(on_status=bubble.push_step)
            if not ok_b:
                interactive_state.pop(target, None); bubble.finish(msg_b); return True
            try:
                _, res = bridge_http_call(TG_BRIDGE_PORT, "/send_code", "POST", {"phone": t}, timeout=45)
                if res.get("ok"):
                    st["step"] = "code"
                    bubble.finish("📩 *تم إرسال كود التحقق إلى حسابك في تيليجرام!*\nأرسل الآن **كود التحقق**:")
                else:
                    interactive_state.pop(target, None)
                    bubble.finish(f"⚠️ تعذر إرسال الكود: {res.get('error', res)}")
            except Exception as e:
                interactive_state.pop(target, None)
                bubble.finish(format_user_error("فشل إرسال كود تيليجرام", e))
            return True
        if step == "code":
            try:
                _, res = bridge_http_call(TG_BRIDGE_PORT, "/verify_code", "POST", {"code": t}, timeout=30)
                if res.get("connected"):
                    interactive_state.pop(target, None)
                    send_text_msg(target, "🎉 *تم ربط حساب تيليجرام بنجاح!* يمكنك الآن سؤالي عن محادثاتك أو إرسال رسائل.", live=False)
                elif res.get("step") == "2fa_needed":
                    st["step"] = "2fa"
                    send_text_msg(target, "🔐 الحساب محمي بكلمة مرور التحقق بخطوتين (2FA). أرسل **كلمة المرور** الآن:", live=False)
                else:
                    send_text_msg(target, "⚠️ لم يكتمل الدخول بعد. تأكد من الكود وأرسله مجدداً (أو `/cancel`):", live=False)
            except Exception as e:
                interactive_state.pop(target, None)
                send_text_msg(target, format_user_error("فشل التحقق", e), live=False)
            return True
        if step == "2fa":
            interactive_state.pop(target, None)
            try:
                _, res = bridge_http_call(TG_BRIDGE_PORT, "/verify_2fa", "POST", {"password": t}, timeout=30)
                if res.get("connected"):
                    send_text_msg(target, "🎉 *تم تأكيد كلمة المرور وربط تيليجرام بنجاح!*", live=False)
                else:
                    send_text_msg(target, "⚠️ كلمة المرور غير صحيحة أو انتهت الجلسة. جرّب `/tg` من جديد.", live=False)
            except Exception as e:
                send_text_msg(target, format_user_error("فشل التحقق الثنائي", e), live=False)
            return True

    return False

def handle_bot_command(target, item_id, cmd_text, image_bytes=None, filename="", inline_data_url=None):
    parts = cmd_text.strip().split(None, 1)
    cmd = parts[0].lower()
    rest = parts[1].strip() if len(parts) > 1 else ""
    cfg = load_config()
    set_stage_reaction(target, item_id, "⏳")

    if cmd in ("/start", "/help"):
        send_long_reply(target, welcome_text(cfg))
        set_stage_reaction(target, item_id, "👍")
        return True

    if cmd == "/wa":
        if rest.lower() in ("qr", "status", "chats", "logout"):
            bubble = LiveBubble(target, header="💬 *أعمل على ربط واتساب...*")
            bubble.start("أفحص جاهزية جسر واتساب...")
            res = handle_social_bridge_tool({"platform": "whatsapp", "action": rest.lower()}, target=target, on_status=bubble.push_step)
            if res.startswith("✅"):
                bubble.discard()
                set_stage_reaction(target, item_id, "✅")
            else:
                bubble.finish(res)
                set_stage_reaction(target, item_id, "⚠️" if res.startswith("⚠️") else "✅")
            return True
        if rest and re.sub(r"\D", "", rest):
            interactive_state[target] = {"mode": "wa_wizard", "step": "choose"}
            return handle_interactive_followup(target, item_id, rest)
        interactive_state[target] = {"mode": "wa_wizard", "step": "choose"}
        send_text_msg(
            target,
            "💬 *ربط واتساب (WhatsApp Web) — خفيف وسريع بدون متصفح*\n\n"
            "1️⃣ *الأسهل:* أرسل رقم هاتفك الآن مع رمز الدولة (مثال: `96777xxxxxxx`) وسأعطيك كود الربط المكون من 8 أرقام.\n"
            "2️⃣ *الطريقة الثانية:* أرسل `2` للحصول على **QR Code** ومسحه من هاتفك.\n\n"
            "_(أو `/cancel` للإلغاء)_",
            live=False,
        )
        return True

    if cmd == "/tg":
        if rest.lower() in ("qr", "status", "chats"):
            bubble = LiveBubble(target, header="✈️ *أعمل على ربط تيليجرام...*")
            bubble.start("أفحص جاهزية جسر تيليجرام...")
            res = handle_social_bridge_tool({"platform": "telegram", "action": rest.lower()}, target=target, on_status=bubble.push_step)
            if res.startswith("✅"):
                bubble.discard()
                set_stage_reaction(target, item_id, "✅")
            else:
                bubble.finish(res)
                set_stage_reaction(target, item_id, "⚠️" if res.startswith("⚠️") else "✅")
            return True
        env = detect_runtime_env()
        ram_warn = "\n⚠️ _ملاحظة لجهازك: الذاكرة منخفضة نسبياً، إذا ثقل المتصفح يمكنك استخدام Bot Token أو ApiId._" if (env["is_termux"] or env["ram_mb"] < 1500) else ""
        interactive_state[target] = {"mode": "tg_wizard", "step": "choose"}
        send_text_msg(
            target,
            "✈️ *ربط تيليجرام (بدون ApiKey / ApiHash)*\n\n"
            "1️⃣ *الطريقة الأسهل:* الربط برقم الهاتف (أطلب منك الرقم ← كود التحقق ← كلمة المرور 2FA).\n"
            "2️⃣ *الطريقة الثانية:* إرسال **QR Code** لمسحه من تطبيق تيليجرام."
            f"{ram_warn}\n\nاختر `1` أو `2` (أو `/cancel` للإلغاء):",
            live=False,
        )
        return True

    if cmd == "/connect":
        send_long_reply(target, social_connect_guide(rest or "all"))
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/apk":
        if rest.lower() == "setup":
            send_long_reply(target, handle_apk_toolchain_tool({"action": "setup_light"}, target=target))
            set_stage_reaction(target, item_id, "✅")
            return True
        info_txt = handle_apk_toolchain_tool({"action": "check_env"}, target=target)
        send_long_reply(
            target,
            f"📱 *بيئة بناء أندرويد (APK) على جهازك:*\n```json\n{info_txt}\n```\n"
            "💡 _اكتب فكرة تطبيق الأندرويد الذي تريده وسأبنيه لك بأخف أداة وأرسله بصيغة `.apk` أو `.zip`!_"
        )
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/voice":
        vcfg = dict(cfg.get("voice") or {})
        if not rest:
            interactive_state[target] = {"mode": "voice_wizard", "step": "choose", "data": {}}
            send_text_msg(
                target,
                f"🎙️ *إعدادات الصوت*\n"
                f"• محرك الاستماع (STT): `{vcfg.get('stt_provider', 'auto')}` ({vcfg.get('stt_model') or 'تلقائي'})\n"
                f"• محرك النطق (TTS): `{vcfg.get('tts_provider', 'edge')}` | وضع الرد: `{vcfg.get('tts_reply_mode', 'auto')}`\n\n"
                "اختر الرقم المناسب أو الصق كود `curl` مباشرة:\n"
                "1️⃣ ربط **Gemini API** (للصوت)\n"
                "2️⃣ ربط **Groq Whisper** (سريع ومجاني)\n"
                "3️⃣ ربط **OpenAI Whisper**\n"
                "4️⃣ ربط **Custom STT**\n"
                "5️⃣ إعدادات النطق **TTS** (`edge-tts` المجاني / إيقاف)\n\n"
                "💡 _أو اختصرها بأمر واحد: `/voice groq YOUR_KEY` أو `/voice gemini YOUR_KEY`_",
                live=False,
            )
            return True
        if "curl " in rest.lower() or rest.lower().startswith("curl"):
            try:
                p = parse_curl_command(rest)
                vcfg.update({"stt_provider": "custom", "stt_api_key": p["api_key"], "stt_endpoint": p["endpoint"], "stt_model": p.get("model") or "whisper-1", "stt_headers": p.get("headers") or {}})
                cfg["voice"] = vcfg; save_config(cfg)
                send_text_msg(target, f"✅ تم ربط Custom STT: `{p['endpoint']}`", live=False)
            except Exception as e:
                send_text_msg(target, format_user_error("تعذر تحليل curl", e), live=False)
            return True
        vargs = rest.split()
        sub = vargs[0].lower()
        if sub in ("gemini", "groq", "openai") and len(vargs) >= 2:
            vcfg["stt_provider"] = sub
            vcfg["stt_api_key"] = vargs[1]
            if len(vargs) > 2:
                vcfg["stt_model"] = vargs[2]
            else:
                chosen_m = {"gemini": "gemini-2.5-flash", "groq": "whisper-large-v3-turbo", "openai": "whisper-1"}[sub]
                try:
                    cands = discover_stt_models(sub, vargs[1])
                    if cands:
                        chosen_m = cands[0]
                except AIError as e:
                    send_text_msg(target, format_user_error("فشل التحقق من مفتاح الصوت", e), live=False)
                    return True
                vcfg["stt_model"] = chosen_m
            cfg["voice"] = vcfg; save_config(cfg)
            send_text_msg(target, f"✅ تم ضبط الصوت واكتشاف النموذج المتاح تلقائياً: `{sub}` (`{vcfg['stt_model']}`).", live=False)
            return True
        if sub == "tts" and len(vargs) >= 2:
            vcfg["tts_provider"] = vargs[1].lower()
            if len(vargs) > 2: vcfg["tts_voice"] = vargs[2]
            cfg["voice"] = vcfg; save_config(cfg)
            send_text_msg(target, f"🔊 تم ضبط النطق TTS على `{vcfg['tts_provider']}` ({vcfg.get('tts_voice')}).", live=False)
            return True
        if sub == "mode" and len(vargs) >= 2 and vargs[1].lower() in ("auto", "always", "never"):
            vcfg["tts_reply_mode"] = vargs[1].lower()
            cfg["voice"] = vcfg; save_config(cfg)
            send_text_msg(target, f"🎚️ تم ضبط وضع الرد الصوتي على `{vcfg['tts_reply_mode']}`.", live=False)
            return True
        send_text_msg(target, "⚠️ صيغة `/voice`: `/voice gemini KEY` | `/voice groq KEY` | `/voice tts edge` | `/voice mode auto|always|never`", live=False)
        return True

    if cmd == "/role":
        if not rest:
            cur = cfg.get("role_mode", "auto")
            lines = [f"🎭 *وضع التخصص والصلاحيات الحالي:* `{cur}`\n"]
            lines.append("• `/role auto` — تكيّف ذكي تلقائي حسب طلبك ✨")
            for rk, rv in ROLE_PROFILES.items():
                lines.append(f"• `/role {rk}` — {rv['label']}")
            send_text_msg(target, "\n".join(lines), live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        rk = rest.lower()
        if rk in ("auto", "dev", "designer", "marketer", "general"):
            cfg["role_mode"] = rk
            save_config(cfg)
            lbl = "تلقائي ذكي" if rk == "auto" else ROLE_PROFILES[rk]["label"]
            send_text_msg(target, f"✅ تم ضبط التخصص إلى: *{lbl}* 🚀", live=False)
        else:
            send_text_msg(target, "⚠️ القيم المتاحة: `auto`, `dev`, `designer`, `marketer`, `general`", live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/skills":
        if not rest:
            sks = load_custom_skills()
            if not sks:
                send_text_msg(target, "🧩 لا توجد مهارات مخصصة بعد.\nلإضافة مهارة خفيفة أرسل:\n`/skills add <اسم> | <التعليمات>`", live=False)
            else:
                lines = [f"🧩 *المهارات المخصصة ({len(sks)}):*"]
                for s in sks:
                    lines.append(f"• `{s['name']}` — {s['content'][:80]}...")
                lines.append("\n_(للإضافة: `/skills add اسم | تعليمات` | للحذف: `/skills del اسم`)_")
                send_long_reply(target, "\n".join(lines))
            set_stage_reaction(target, item_id, "✅")
            return True
        if rest.lower().startswith("add ") and "|" in rest:
            sname, scont = [x.strip() for x in rest[4:].split("|", 1)]
            sname = re.sub(r"[^a-zA-Z0-9_-]", "_", sname)
            os.makedirs(SKILLS_DIR, exist_ok=True)
            with open(os.path.join(SKILLS_DIR, f"{sname}.md"), "w", encoding="utf-8") as f:
                f.write(scont)
            send_text_msg(target, f"✅ تم حفظ المهارة `{sname}` بنجاح! ستعمل تلقائياً دون تضخيم الوكيل.", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        if rest.lower().startswith("del "):
            sname = re.sub(r"[^a-zA-Z0-9_-]", "_", rest[4:].strip())
            fp = os.path.join(SKILLS_DIR, f"{sname}.md")
            if os.path.isfile(fp):
                os.unlink(fp)
                send_text_msg(target, f"🗑️ تم حذف المهارة `{sname}`.", live=False)
            else:
                send_text_msg(target, f"⚠️ المهارة `{sname}` غير موجودة.", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        send_text_msg(target, "⚠️ استخدم `/skills add اسم | تعليمات` أو `/skills del اسم`.", live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/projects":
        if not rest or rest.lower() == "list":
            send_long_reply(target, "🗂️ *قائمة المشاريع:*\n\n" + handle_project_manager_tool({"action": "list"}, target=target) + "\n\n💡 _لفتح مشروع واستكماله: `/projects open p001` | لعرض الخريطة: `/projects map p001`_")
            set_stage_reaction(target, item_id, "✅")
            return True
        sub_p = rest.split(None, 1)
        s_act = sub_p[0].lower()
        s_id = sub_p[1].strip() if len(sub_p) > 1 else ""
        if s_act in ("open", "resume") and s_id:
            res = handle_project_manager_tool({"action": "open", "project_id": s_id}, target=target)
            send_long_reply(target, f"📂 *تم تفعيل المشروع `{s_id}` لاستكماله!*\n```json\n{res[:3500]}\n```")
            set_stage_reaction(target, item_id, "✅")
            return True
        if s_act == "map":
            res = handle_project_manager_tool({"action": "get_map", "project_id": s_id}, target=target)
            send_long_reply(target, f"🗺️ *خريطة تنفيذ المشروع:*\n```json\n{res[:3500]}\n```")
            set_stage_reaction(target, item_id, "✅")
            return True
        send_text_msg(target, "⚠️ استخدم `/projects` أو `/projects open <id>` أو `/projects map <id>`.", live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/profile":
        uprof = load_user_profile()
        if not rest:
            txt_p = format_user_profile_prompt(uprof) or "_(لم يتم تسجيل تفضيلات دائمة بعد.)_"
            send_long_reply(
                target,
                f"👤 *ملف متطلباتك وأسلوبك الدائم (`user_profile.json`):*\n\n{txt_p}\n\n"
                "💡 _أمثلة للتعديل السريع:_\n"
                "• `/profile role مبرمج`\n"
                "• `/profile style رد مختصر ومباشر`\n"
                "• `/profile rule لا تسألني قبل كتابة الكود`\n"
                "• `/profile clear`"
            )
            set_stage_reaction(target, item_id, "✅")
            return True
        if rest.lower() in ("clear", "reset"):
            save_user_profile(dict(DEFAULT_USER_PROFILE))
            send_text_msg(target, "🧹 تم مسح ملف متطلبات المستخدم الدائم.", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        sub_u = rest.split(None, 1)
        k_u = sub_u[0].lower()
        v_u = sub_u[1].strip() if len(sub_u) > 1 else ""
        if k_u in ("role", "profession") and v_u:
            uprof["profession"] = v_u
        elif k_u == "style" and v_u:
            uprof["reply_style"] = v_u
        elif k_u == "lang" and v_u:
            uprof["language"] = v_u
        elif k_u == "rule" and v_u:
            uprof.setdefault("rules", []).append(v_u)
        elif k_u == "stack" and v_u:
            uprof.setdefault("preferred_stack", []).append(v_u)
        else:
            uprof.setdefault("rules", []).append(rest)
        save_user_profile(uprof)
        send_long_reply(target, f"✅ *تم تحديث ملف المستخدم الدائم:*\n{format_user_profile_prompt(uprof)}")
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/remember":
        if not rest:
            mem = load_user_memory()
            facts = mem.get("facts") or []
            if not facts:
                send_text_msg(target, "🧠 الذاكرة الدائمة فارغة. أرسل `/remember <حقيقة أو تفضيل>` لحفظها.", live=False)
            else:
                send_long_reply(target, "🧠 *الذاكرة الدائمة:*\n" + "\n".join(f"{i}. {f}" for i, f in enumerate(facts, 1)))
            set_stage_reaction(target, item_id, "✅")
            return True
        if rest.lower() in ("clear", "reset"):
            save_user_memory({"facts": [], "prefs": {}})
            send_text_msg(target, "🧹 تم مسح الذاكرة الدائمة.", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        add_memory_fact(rest)
        send_text_msg(target, f"🧠 تم الحفظ في الذاكرة الدائمة: _{rest}_", live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/tasks":
        running = list_running_tasks(target=target)
        if not running:
            send_text_msg(target, "📋 لا توجد مهام ذكاء اصطناعي قيد التنفيذ حالياً.", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        lines = [f"📋 *المهام الجارية حالياً ({len(running)}):*\n"]
        for t in running:
            dur = int(time.time() - t["start_ts"])
            spd = " ⚡(مسرّعة)" if t["speed_event"].is_set() else ""
            lines.append(f"• `{t['id']}`{spd} — _{t['title']}_ ({dur}ث)")
        lines.append("\n💡 _لإلغاء مهمة: `/cancel <id>` | لتسريع مهمة بالتوازي: `/speed <id>`_")
        send_long_reply(target, "\n".join(lines))
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/speed":
        running = list_running_tasks(target=target)
        if not rest and len(running) > 1:
            lines = ["⚡ *حدد رقم المهمة لتسريعها بالتوازي:*\n"]
            for t in running:
                lines.append(f"• `/speed {t['id']}` — _{t['title']}_")
            send_long_reply(target, "\n".join(lines))
            set_stage_reaction(target, item_id, "👍")
            return True
        task = resolve_task_by_id(rest, target=target)
        if not task or task["status"] != "running":
            send_text_msg(target, "⚠️ لم يتم العثور على مهمة جارية بهذا المعرّف. أرسل `/tasks` لعرض المهام الجارية.", live=False)
            set_stage_reaction(target, item_id, "⚠️")
            return True
        task["speed_event"].set()
        b = task.get("bubble")
        if b:
            with b.lock:
                b.header = f"⚡ *أعمل على طلبك الآن (وضع التسريع المتوازي)...* (`{task['id']}`)"
            b.push_step("⚡ تم تفعيل وضع التسريع: أقوم بتقسيم الخطوات وتشغيلها بالتوازي...")
        send_text_msg(target, f"⚡ تم تفعيل *وضع التسريع المتوازي* للمهمة `{task['id']}`! سيتم تنفيذ خطواتها المتعددة بالتوازي لأقصى سرعة.", live=False)
        set_stage_reaction(target, item_id, "⚡")
        return True

    if cmd == "/jobs":
        if rest.lower().startswith("stop "):
            send_text_msg(target, stop_background_job(rest[5:].strip()), live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        running = list_running_tasks(target=target)
        ai_part = ""
        if running:
            ai_lines = [f"🤖 *مهام الوكيل الجارية ({len(running)}):*"]
            for t in running:
                dur = int(time.time() - t["start_ts"])
                spd = " ⚡" if t["speed_event"].is_set() else ""
                ai_lines.append(f"• `{t['id']}`{spd} — _{t['title']}_ ({dur}ث) | `/cancel {t['id']}` | `/speed {t['id']}`")
            ai_part = "\n".join(ai_lines) + "\n\n"
        send_long_reply(target, ai_part + get_background_job_status(rest or None))
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/usage":
        if not os.path.isfile(USAGE_FILE):
            send_text_msg(target, "📊 لا توجد إحصائيات استهلاك مسجلة بعد.", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        with open(USAGE_FILE, "r", encoding="utf-8") as f:
            stats = json.load(f)
        lines = ["📊 *إحصائيات الاستهلاك وزمن الاستجابة:*\n"]
        for pname, d in stats.items():
            avg_ms = int(d["total_ms"] / max(1, d["calls"]))
            lines.append(f"• `{pname}`: طلبات `{d['calls']}` | أخطاء `{d['errors']}` | متوسط `{avg_ms} ms` | إدخال `~{d['in_chars']//4}` توكن | إخراج `~{d['out_chars']//4}` توكن")
        send_long_reply(target, "\n".join(lines))
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd in ("/send", "/sendfile", "/getfile"):
        if not rest:
            send_text_msg(target, "📤 أرسل مسار الملف هكذا:\n`/send /path/to/file.pdf`\nأو مع وصف:\n`/send report.zip | نسخة المشروع النهائية`", live=False)
            return True
        fpath_arg, cap_arg = [x.strip() for x in rest.split("|", 1)] if "|" in rest else (rest.strip(), "")
        react_msg(target, item_id, "⏳", add=True)
        bubble = LiveBubble(target, header="📤 *جارٍ إرسال الملف...*")
        bubble.start(f"تجهيز وإرسال: `{os.path.basename(fpath_arg)}`")
        ok_s, msg_s = send_file_msg(target, fpath_arg, caption=cap_arg)
        bubble.finish(f"{'✅' if ok_s else '❌'} {msg_s}")
        react_msg(target, item_id, "⏳", add=False)
        react_msg(target, item_id, "✅" if ok_s else "😢", add=True)
        return True

    if cmd == "/files":
        lines = [f"📂 *مجلد المشاريع:* `{PROJECTS_DIR}`", f"📁 *مجلد SimpleX:* `{FILES_DIR}`\n"]
        found = []
        for d in (PROJECTS_DIR, FILES_DIR):
            if os.path.isdir(d):
                for fn in os.listdir(d):
                    fp = os.path.join(d, fn)
                    if os.path.isfile(fp):
                        found.append((os.path.getmtime(fp), fn, os.path.getsize(fp), fp))
        found.sort(reverse=True)
        if not found:
            lines.append("_(لا توجد ملفات محفوظة حالياً.)_")
        else:
            lines.append(f"*أحدث الملفات ({min(len(found), 20)} من {len(found)}):*")
            for _, fn, sz, fp in found[:20]:
                lines.append(f"• `{fn}` ({human_size(sz)}) — `{fp}`")
        send_long_reply(target, "\n".join(lines))
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/sysinfo":
        send_long_reply(target, collect_device_info())
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/exec":
        if not rest:
            send_text_msg(target, "💻 أرسل الأمر بعد `/exec`، مثال:\n`/exec uname -a && df -h`", live=False)
            set_stage_reaction(target, item_id, "👍")
            return True
        set_stage_reaction(target, item_id, "⚙️")
        bubble = LiveBubble(target, header="⚙️ *أعمل على تنفيذ أمر النظام...*")
        bubble.start(f"أقوم بتشغيل الأمر: `{rest[:60]}`...")
        cur_cwd = get_target_cwd(target)
        ok_run, out, new_cwd = execute_shell_with_cwd(rest, timeout=60, cwd=cur_cwd)
        if new_cwd: chat_cwds[target] = new_cwd
        if not ok_run and out.startswith("BLOCKED_DANGEROUS:"):
            reason = out.split(":", 1)[1]
            code = str(random.randint(1000, 9999))
            pending_confirmations[target] = {"code": code, "type": "exec_cmd", "expires": time.time() + 120, "payload": rest}
            set_stage_reaction(target, item_id, "🛡️")
            bubble.finish(f"🛡️ *حماية النظام — مطلوب تأكيد واعٍ!*\n\n• *الأمر:* `{rest}`\n• *السبب:* {reason}\n\nللتنفيذ أرسل: `{code}`\nللإلغاء: `/cancel`")
            return True
        bubble.finish(f"{'✅' if ok_run else '⚠️'} *نتيجة الأمر* (`{rest[:50]}`):\n```\n{out}\n```")
        set_stage_reaction(target, item_id, "✅" if ok_run else "⚠️")
        return True

    if cmd == "/cancel":
        if rest:
            task = resolve_task_by_id(rest, target=target)
            if not task or task["status"] != "running":
                send_text_msg(target, f"⚠️ لا توجد مهمة جارية بالمعرّف `{rest}`. أرسل `/tasks` لعرض المهام.", live=False)
                set_stage_reaction(target, item_id, "⚠️")
                return True
            task["cancel_event"].set()
            task["status"] = "cancelled"
            set_stage_reaction(task["target"], task["item_id"], "🛑")
            b = task.get("bubble")
            if b:
                b.finish(f"🛑 *تم إلغاء المهمة* (`{task['id']}`).")
            send_text_msg(target, f"🛑 تم إلغاء المهمة `{task['id']}` بنجاح.", live=False)
            set_stage_reaction(target, item_id, "👌")
            return True
        had_pending = bool(interactive_state.pop(target, None) or pending_confirmations.pop(target, None))
        running = list_running_tasks(target=target)
        if not had_pending and running:
            lines = ["ℹ️ لإلغاء مهمة محددة أرسل رقمها:\n"]
            for t in running:
                lines.append(f"• `/cancel {t['id']}` — _{t['title']}_")
            send_long_reply(target, "\n".join(lines))
            set_stage_reaction(target, item_id, "👍")
            return True
        send_text_msg(target, "👌 تم إلغاء الإجراء المعلق.", live=False)
        set_stage_reaction(target, item_id, "👌")
        return True

    if cmd in ("/new", "/clear", "/reset"):
        with history_lock:
            chat_histories.pop(target, None)
            chat_summaries.pop(target, None)
            chat_task_ledgers.pop(target, None)
        chat_cwds.pop(target, None)
        save_histories()
        send_text_msg(target, "🧹 *تم مسح ذاكرة المحادثة بنجاح!* ✨", live=False)
        set_stage_reaction(target, item_id, "🧹")
        return True

    if cmd == "/add":
        if not rest:
            interactive_state[target] = {"mode": "add_wizard", "step": "choose", "data": {}}
            send_text_msg(target, "🔌 *إضافة مزود ذكاء اصطناعي جديد*\n\nأرسل كود `curl` مباشرة، أو اختر الرقم:\n1️⃣ OpenAI\n2️⃣ Anthropic (Claude)\n3️⃣ Google Gemini\n4️⃣ Custom\n\n_(أو `/cancel` للإلغاء)_", live=False)
            return True
        if "curl " in rest.lower() or rest.lower().startswith("curl"):
            try: test_and_save_provider(target, item_id, parse_curl_command(rest))
            except Exception as e: send_text_msg(target, format_user_error("تعذر قبول كود curl", e), live=False)
            return True
        args = rest.split()
        if len(args) >= 3:
            ptype = args[0].lower()
            if ptype not in ("openai", "anthropic", "gemini", "custom"):
                send_text_msg(target, "⚠️ استخدم: `openai` أو `anthropic` أو `gemini` أو `custom`.", live=False)
                return True
            ep, key = args[1], args[2]
            model = args[3] if len(args) > 3 else {"openai": "gpt-4o-mini", "anthropic": "claude-3-5-sonnet-latest", "gemini": "gemini-2.5-flash"}.get(ptype, "default")
            test_and_save_provider(target, item_id, {"type": ptype, "name": f"{ptype.upper()} ({model})", "endpoint": ep, "api_key": key, "model": model, "headers": {}})
            return True
        send_text_msg(target, "⚠️ الصيغة: `/add <type> <endpoint> <apikey> [model]` أو أرسل `/add` للمعالج التفاعلي.", live=False)
        return True

    if cmd == "/backup":
        bubble = LiveBubble(target, header="⏳ *جارٍ النسخ الاحتياطي...*")
        bubble.start("أقوم بضغط الإعدادات والكود وقواعد البيانات محلياً...")
        try:
            bpath, sz_kb, removed = perform_user_backup()
            bubble.finish(f"✅ *تم إنشاء النسخة الاحتياطية!*\n• 📁 `{os.path.basename(bpath)}` (`{sz_kb} KB`) | 🧹 محذوف قديم: `{removed}`")
            set_stage_reaction(target, item_id, "🎉")
        except Exception as e:
            bubble.finish(format_user_error("فشل النسخ الاحتياطي", e))
            set_stage_reaction(target, item_id, "😢")
        return True

    if cmd in ("/restore", "/restoresys"):
        is_sys = (cmd == "/restoresys")
        react_msg(target, item_id, "⏳", add=True)
        bubble = LiveBubble(target, header="⏳ *جارٍ الاستعادة الآمنة...*")
        bubble.start("فك الأرشيف وتجهيز الاستعادة...")
        try:
            kind, has_db = perform_restore(force_system=is_sys)
            bubble.finish(f"✅ *تمت الاستعادة من:* `{kind}`\n🔄 _إعادة تشغيل الوكيل والمحرك بأمان الآن..._")
            save_pending_restart_notify(target, bubble.msg_id, kind=("restoresys" if is_sys else "restore"))
            react_msg(target, item_id, "⏳", add=False)
            if has_db:
                schedule_background_restart(f"bash {shlex.quote(SCRIPT_PATH)} restart")
            else:
                time.sleep(0.8)
                os.execv(sys.executable, [sys.executable] + sys.argv)
        except Exception as e:
            bubble.finish(format_user_error("فشلت الاستعادة", e))
            react_msg(target, item_id, "⏳", add=False)
        return True

    if cmd == "/rename":
        if not rest:
            send_text_msg(target, "✏️ `/rename اسم_جديد | وصف_اختياري`", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        new_name, new_bio = [x.strip() for x in rest.split("|", 1)] if "|" in rest else (rest.strip(), None)
        ok_p, err_p = update_simplex_profile(display_name=new_name, bio=new_bio)
        if not ok_p:
            send_text_msg(target, format_user_error("تعذر التحديث", RuntimeError(err_p)), live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        cfg["bot_name"] = new_name
        if new_bio is not None: cfg["bot_bio"] = new_bio
        save_config(cfg)
        send_text_msg(target, f"🎉 تم تغيير الاسم إلى *{new_name}*", live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd in ("/rebio", "/bio", "/desc", "/setbio"):
        if not rest:
            interactive_state[target] = {"mode": "awaiting_bio"}
            send_text_msg(target, "📝 أرسل الآن **الوصف الجديد** للوكيل (أو `/cancel`):", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        ok_p, err_p = update_simplex_profile(bio=rest)
        if ok_p:
            cfg["bot_bio"] = rest; save_config(cfg)
            send_text_msg(target, f"🎉 تم تحديث الوصف إلى: {rest}", live=False)
        else:
            send_text_msg(target, format_user_error("تعذر تحديث الوصف", RuntimeError(err_p)), live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd in ("/rephoto", "/avatar"):
        if image_bytes is not None or inline_data_url is not None:
            try:
                avatar_url = prepare_image_data_url(raw_bytes=image_bytes, filename=filename, data_url=inline_data_url, max_bytes=AVATAR_MAX_BYTES)
                ok_p, err_p = update_simplex_profile(avatar_data_url=avatar_url)
                if not ok_p: raise RuntimeError(err_p)
                cfg["bot_avatar"] = avatar_url; save_config(cfg)
                send_text_msg(target, "🤩 تم تحديث صورة الوكيل بنجاح!", live=False)
            except Exception as e:
                send_text_msg(target, format_user_error("تعذر تحديث الصورة", e), live=False)
        else:
            interactive_state[target] = {"mode": "awaiting_avatar"}
            send_text_msg(target, "🖼️ أرسل الآن الصورة لتعيينها للوكيل (أو `/cancel`):", live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/mood":
        m_map = {"مرح": "joyful", "1": "joyful", "joyful": "joyful", "محترف": "pro", "2": "pro", "pro": "pro", "تقني": "tech", "3": "tech", "tech": "tech"}
        if not rest:
            send_text_msg(target, f"🎭 الأسلوب الحالي: `{cfg.get('personality', 'joyful')}`\n• `/mood مرح` | `/mood محترف` | `/mood تقني`", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        chosen = m_map.get(rest.lower())
        if chosen: cfg["personality"] = chosen
        else: cfg["custom_system_prompt"] = rest
        save_config(cfg)
        send_text_msg(target, f"🎭 تم تحديث الأسلوب: *{rest}* ✨", live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/providers":
        if rest.lower() in ("reset", "clear", "horde"):
            cfg["active_provider"] = None; save_config(cfg)
            send_text_msg(target, "🔄 تم الرجوع إلى Ai H (Gemma 4).", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        saved = cfg.get("saved_providers") or []
        if rest.isdigit():
            idx = int(rest) - 1
            if 0 <= idx < len(saved):
                cfg["active_provider"] = saved[idx]; save_config(cfg)
                send_text_msg(target, f"✅ تم التبديل إلى: `{saved[idx]['name']}`", live=False)
            else:
                send_text_msg(target, "⚠️ رقم المزود غير موجود.", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        act = cfg.get("active_provider")
        lines = [f"🔌 *المزود النشط:* `{act['name'] if act else 'Ai H (Gemma 4)'}`"]
        for idx, p in enumerate(saved, 1):
            lines.append(f"{idx}. `{p['name']}` — `{p['type']}`")
        send_text_msg(target, "\n".join(lines), live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/status":
        models = fetch_ai_text_models(force=True)
        st = load_agent_state()
        act = cfg.get("active_provider")
        send_text_msg(
            target,
            f"📊 *حالة {cfg.get('bot_name', DEFAULT_BOT_NAME)}*\n"
            f"• 🔐 المالك: `@{st.get('owner_contact_id')}` | رابط الدعوة: {'محذوف ✅' if st.get('address_deleted') else 'قيد التحقق'}\n"
            f"• 🤖 المزود: `{act['name'] if act else 'Ai H (Gemma 4)'}` | احتياطي: `{len(models)}` نموذج\n"
            f"• 🎭 الدور: `{cfg.get('role_mode', 'auto')}` | الأسلوب: `{cfg.get('personality', 'joyful')}`",
            live=False,
        )
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/mymodel":
        act = cfg.get("active_provider")
        send_text_msg(target, f"🤖 *النموذج الحالي:* `{(act.get('model') or act.get('name')) if act else 'Ai H (Gemma 4)'}`", live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/model":
        saved = cfg.get("saved_providers") or []
        act = cfg.get("active_provider")
        if not rest:
            send_text_msg(target, "أرسل `/model <الاسم>` أو `/model default`.", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        ql = rest.lower()
        if ql in ("default", "reset", "aih", "horde", "gemma4"):
            cfg["active_provider"] = None; save_config(cfg)
            send_text_msg(target, "✅ تم التبديل إلى `Ai H (Gemma 4)`", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        matched = next((p for p in saved if ql in (p.get("model") or "").lower() or ql in (p.get("name") or "").lower()), None)
        if matched:
            cfg["active_provider"] = matched; save_config(cfg)
            send_text_msg(target, f"✅ تم التبديل إلى: `{matched.get('model') or matched.get('name')}`", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        if act and act.get("api_key"):
            np = dict(act); np["model"] = rest; np["name"] = f"{(np.get('type') or 'custom').upper()} ({rest})"
            cfg["active_provider"] = np; save_config(cfg)
            send_text_msg(target, f"✅ تم التبديل إلى: `{rest}`", live=False)
            set_stage_reaction(target, item_id, "✅")
            return True
        send_text_msg(target, f"⚠️ لم يتم العثور على `{rest}`. استخدم `/add` أو `/models`.", live=False)
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/models":
        saved = cfg.get("saved_providers") or []
        models = fetch_ai_text_models(force=True)
        lines = []
        if saved:
            lines.append("⭐ *النماذج المضافة:*")
            for idx, p in enumerate(saved, 1):
                lines.append(f"{idx}. `{p.get('model') or p.get('name')}` ({p.get('type', 'custom').upper()})")
        if models:
            lines.append(f"\n🤖 *نماذج Ai H المتاحة ({len(models)}):*")
            for idx, m in enumerate(models[:12], 1):
                lines.append(f"{idx}. `{short_name(m['name'])}` (عمال: `{m.get('count', 0)}`)")
        send_long_reply(target, "\n".join(lines) or "لا توجد نماذج متاحة حالياً.")
        set_stage_reaction(target, item_id, "✅")
        return True

    if cmd == "/update":
        bubble = LiveBubble(target, header="⏳ *جارٍ التحديث من GitHub...*")
        bubble.start("أقوم بتنزيل النسخة الأحدث من GitHub...")
        upd_url = "https://raw.githubusercontent.com/M-Z-Developer/SimpleX-Agent/main/SimpleXAgent.sh"
        tmp_dl = SCRIPT_PATH + ".update.tmp"
        try:
            dl_cmd = ["curl", "-fsSL", "-o", tmp_dl, upd_url] if shutil.which("curl") else ["wget", "-qO", tmp_dl, upd_url]
            p_dl = subprocess.run(dl_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
            if p_dl.returncode != 0 or not os.path.isfile(tmp_dl) or os.path.getsize(tmp_dl) < 1000:
                raise RuntimeError("فشل التنزيل من GitHub")
            p_chk = subprocess.run(["bash", "-n", tmp_dl], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)
            if p_chk.returncode != 0:
                raise RuntimeError("خطأ صياغة في الملف المنزّل")
            os.chmod(tmp_dl, 0o755)
            os.replace(tmp_dl, SCRIPT_PATH)
            if os.path.exists(SELF_IMPROVED_FLAG):
                os.unlink(SELF_IMPROVED_FLAG)
            bubble.finish("✅ *تم التحديث!*\n🔄 _جارٍ إعادة التشغيل الآن..._")
            save_pending_restart_notify(target, bubble.msg_id, kind="update")
            set_stage_reaction(target, item_id, "🎉")
            schedule_background_restart(f"bash {shlex.quote(SCRIPT_PATH)} restart")
        except Exception as e:
            if os.path.exists(tmp_dl):
                try: os.unlink(tmp_dl)
                except Exception: pass
            bubble.finish(format_user_error("فشل التحديث من GitHub", e))
            set_stage_reaction(target, item_id, "😢")
        return True

    if cmd in ("/improve", "/evolve"):
        if not rest:
            send_text_msg(target, "🧩 اكتب التطوير المطلوب: `/improve أضف ميزة كذا`", live=False)
            return True
        handle_self_improve(target, item_id, rest)
        return True

    return False

def get_history_copy(target):
    with history_lock:
        return list(chat_histories.get(target) or [])

def update_compact_summary(target, dropped_msgs, file_note=""):
    with history_lock:
        prev = chat_summaries.get(target) or ""
        notes = [prev] if prev else []
        for dm in dropped_msgs:
            role_tag = "مستخدم" if dm.get("role") == "user" else "وكيل"
            snippet = re.sub(r"\s+", " ", str(dm.get("content") or "")).strip()[:140]
            if snippet:
                notes.append(f"{role_tag}: {snippet}")
        if file_note:
            notes.append(f"مرجع: {file_note}")
        joined = " | ".join(notes)
        if len(joined) > SUMMARY_MAX_CHARS:
            joined = joined[-SUMMARY_MAX_CHARS:]
        chat_summaries[target] = joined

def append_history(target, user_text, assistant_text, had_image=False, file_note=""):
    u_txt = f"[{file_note}] {user_text}".strip() if file_note else (f"[صورة] {user_text}".strip() if had_image else user_text)
    u_txt = u_txt or "[ملف]"
    with history_lock:
        hist = list(chat_histories.get(target) or [])
        hist.append({"role": "user", "content": u_txt[:800]})
        hist.append({"role": "assistant", "content": assistant_text[:1000]})
        if len(hist) > MAX_HISTORY_MSGS:
            dropped = hist[:-MAX_HISTORY_MSGS]
            hist = hist[-MAX_HISTORY_MSGS:]
        else:
            dropped = []
        chat_histories[target] = hist
    if dropped or file_note:
        update_compact_summary(target, dropped, file_note=file_note)
    save_histories()

# ==================== محرك المعالجة والتفكير والأدوات المتعدد ====================
MUTATING_TOOLS = {"write_file", "edit_file", "run_shell", "start_bg_job", "send_file", "send_voice", "apk_toolchain"}
HALLUCINATED_INTENT_RE = re.compile(
    r"(?:جاري\s+(?:الآن\s+)?(?:كتابة|إنشاء|بناء|تجهيز|تعديل)|سأقوم\s+الآن\s+ب|خليك\s+معي\s+ثواني|ثواني\s+وأكون\s+خلصت|أبدأ\s+بكتابة\s+الكود\s+الآن)",
    re.I,
)

class LoopGuard:
    """كاشف التكرار والتوقف بدون تقدم حقيقي (Zero-Infinite-Loop Guard)."""
    def __init__(self, max_steps=MAX_TOOL_STEPS, stall_limit=STALL_LIMIT):
        self.max_steps = max_steps
        self.stall_limit = stall_limit
        self.seen_readonly = {}   # signature -> cached result
        self.no_progress_streak = 0
        self.mutated_anything = False
        self.nudge_count = 0

    @staticmethod
    def _sig(t_name, t_args):
        try:
            canon = json.dumps(t_args or {}, sort_keys=True, ensure_ascii=False)
        except Exception:
            canon = str(t_args)
        return f"{t_name}::{canon}"

    def check_duplicate_readonly(self, t_name, t_args):
        if t_name in MUTATING_TOOLS:
            return None
        sig = self._sig(t_name, t_args)
        return self.seen_readonly.get(sig)

    def record_outcome(self, t_name, t_args, tool_out, blocked):
        if blocked:
            return
        sig = self._sig(t_name, t_args)
        if t_name in MUTATING_TOOLS:
            is_err = str(tool_out).startswith(("⚠️", "فشل", "تعذر", "الملف غير موجود", "المجلد غير موجود"))
            if not is_err:
                self.mutated_anything = True
                self.no_progress_streak = 0
                self.seen_readonly.clear()  # disk state changed; old reads invalidated
                return
        else:
            if sig not in self.seen_readonly:
                self.seen_readonly[sig] = str(tool_out)[:1200]
                self.no_progress_streak = 0
                return
        self.no_progress_streak += 1

    def is_stalled(self):
        return self.no_progress_streak >= self.stall_limit

def run_ai_job(target, item_id, text, image_bytes=None, filename="", inline_data_url=None, attached_file=None, bypass_danger=False, from_voice=False, voice_ext=".ogg", bubble=None):
    conf = pending_confirmations.get(target)
    if conf and not bypass_danger:
        if time.time() > conf["expires"]:
            pending_confirmations.pop(target, None)
            save_confirmations()
            if text.strip().isdigit() and len(text.strip()) == 4:
                send_text_msg(target, f"⌛ انتهت مهلة كود التأكيد (`{text.strip()}`). أعد إرسال طلبك لتوليد كود جديد.", live=False)
                return
        elif text.strip() in (conf["code"], f"تأكيد {conf['code']}"):
            pending_confirmations.pop(target, None)
            save_confirmations()
            react_msg(target, item_id, "⏳", add=True)
            if conf["type"] == "self_improve":
                bubble = LiveBubble(target, header="⏳ *تنفيذ التطوير المؤكد...*")
                bubble.start("تطبيق التعديل الجراحي...")
                try:
                    apply_surgical_patches(__file__, conf["payload"]["patches"])
                    with open(SELF_IMPROVED_FLAG, "w", encoding="utf-8") as ff:
                        ff.write(time.strftime("%Y-%m-%d %H:%M:%S"))
                    bubble.finish(f"✅ *تم التنفيذ بنجاح!*\n{conf['payload']['explanation']}\n🔄 _إعادة التشغيل..._")
                    react_msg(target, item_id, "⏳", add=False); time.sleep(0.8)
                    os.execv(sys.executable, [sys.executable] + sys.argv)
                except Exception as e:
                    bubble.finish(format_user_error("فشل التعديل بعد التأكيد", e))
                    react_msg(target, item_id, "⏳", add=False)
            elif conf["type"] == "exec_cmd":
                cmd_str = conf["payload"]
                cur_cwd = get_target_cwd(target, role="dev")
                bubble = LiveBubble(target, header="⏳ *تنفيذ الأمر المؤكد...*")
                bubble.start(f"تشغيل: `{cmd_str}`")
                try:
                    proc = subprocess.run(["bash", "-lc", cmd_str], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, cwd=cur_cwd)
                    res_txt = proc.stdout.decode("utf-8", errors="replace").strip() or proc.stderr.decode("utf-8", errors="replace").strip() or f"(رمز الخروج: {proc.returncode})"
                    bubble.finish(f"✅ *تم التنفيذ:*\n```\n{res_txt[:4000]}\n```")
                except Exception as e:
                    bubble.finish(format_user_error("فشل التنفيذ", e))
                react_msg(target, item_id, "⏳", add=False); react_msg(target, item_id, "✅", add=True)
            elif conf["type"] == "dangerous_query":
                react_msg(target, item_id, "⏳", add=False)
                run_ai_job(target, item_id, conf["payload"], bypass_danger=True)
            return

    has_img = (image_bytes is not None or inline_data_url is not None)
    has_file = (attached_file is not None)

    if not has_img and not has_file:
        if DEVICE_INFO_INTENT_RE.match(text.strip()):
            react_msg(target, item_id, "⏳", add=True)
            send_long_reply(target, collect_device_info())
            react_msg(target, item_id, "⏳", add=False); react_msg(target, item_id, "✅", add=True)
            return
        m_exec = DIRECT_EXEC_INTENT_RE.match(text.strip())
        if m_exec:
            handle_bot_command(target, item_id, f"/exec {m_exec.group(1).strip()}")
            return
        if not bypass_danger:
            danger_reasons = check_dangerous_intent(text)
            if danger_reasons:
                code = str(random.randint(1000, 9999))
                pending_confirmations[target] = {"code": code, "type": "dangerous_query", "expires": time.time() + CONFIRM_TTL_SEC, "payload": text}
                save_confirmations()
                react_msg(target, item_id, "🛡️", add=True)
                send_text_msg(target, f"🛡️ *حماية النظام — مطلوب تأكيد واعٍ!*\n\nرصدتُ عملية حساسة: *{'، '.join(danger_reasons)}*.\nللتأكيد أرسل الرقم: `{code}` (صالح 10 دقائق)\nللإلغاء: `/cancel`", live=False)
                return
        if IMPROVE_INTENT_RE.search(text):
            handle_self_improve(target, item_id, text)
            return

    cfg = load_config()
    role = detect_intent_and_role(text, cfg, has_media=has_img, has_file=has_file, file_name=(attached_file["name"] if has_file else ""))
    role_prof = ROLE_PROFILES.get(role, ROLE_PROFILES["general"])
    summary_str = chat_summaries.get(target) or ""
    cur_cwd = get_target_cwd(target, role=role)
    if target not in chat_cwds:
        chat_cwds[target] = cur_cwd

    tts_mode = ((cfg.get("voice") or {}).get("tts_reply_mode") or "auto").lower()
    want_voice_reply = (tts_mode == "always") or (tts_mode == "auto" and from_voice)
    set_stage_reaction(target, item_id, "👀")
    task_obj = register_active_task(target, item_id, text or filename or (attached_file["name"] if has_file else "مهمة"), bubble=bubble)
    task_id = task_obj["id"]
    cancel_ev = task_obj["cancel_event"]
    speed_ev = task_obj["speed_event"]

    if bubble is None:
        bubble = LiveBubble(target, header=f"⏳ *أعمل على طلبك الآن...* (`{task_id}`)", lazy=False)
        task_obj["bubble"] = bubble
        if has_img:
            bubble.start("🖼️ استلمت الصورة، أقوم بفحصها الآن...")
        elif has_file:
            bubble.start(f"📎 استلمت الملف `{attached_file['name']}`، أقوم بقراءته الآن...")
        elif want_voice_reply:
            bubble.start("💭 أفهم طلبك وأجهز الرد الصوتي...")
        else:
            bubble.start("💭 أفهم طلبك وأحدد الخطوات المناسبة...")
    else:
        task_obj["bubble"] = bubble
        with bubble.lock:
            bubble.header = f"⏳ *أعمل على طلبك الآن...* (`{task_id}`)"
        bubble.push_step("💭 أفهم طلبك وأجهز الخطوات المناسبة...")

    file_note = ""
    try:
        img_url = None
        if has_img:
            img_url = prepare_image_data_url(raw_bytes=image_bytes, filename=filename, data_url=inline_data_url)
            bubble.set_status("🖼️ جارٍ تحليل تفاصيل الصورة...")

        need_vision = bool(img_url)
        history = get_history_copy(target)
        if need_vision:
            user_content = [{"type": "text", "text": text or "صف هذه الصورة باختصار ووضوح."}, {"type": "image_url", "image_url": {"url": img_url}}]
        elif has_file:
            fpath, fname = attached_file["path"], attached_file["name"]
            file_note = f"ملف مرفق: {fname} ({fpath})"
            preview = extract_file_preview(fpath, max_chars=5500)
            user_content = f"{text or 'لخّص هذا الملف باختصار وأخبرني أنك جاهز للعمل عليه.'}\n\n[ملف مستلم]\n{preview}"
        else:
            user_content = text

        ctx_msgs = []
        if summary_str:
            ctx_msgs.append({"role": "user", "content": f"[ملخص السياق السابق: {summary_str}]"})
        active_pmap = get_active_project_for_target(target)
        if active_pmap:
            ctx_msgs.append({"role": "user", "content": f"[خريطة المشروع النشط ({active_pmap.get('id')} — {active_pmap.get('name')}):\n{json.dumps(active_pmap, ensure_ascii=False)[:2500]}]"})
        with history_lock:
            ledger_items = list(chat_task_ledgers.get(target) or [])
        if ledger_items:
            ctx_msgs.append({"role": "user", "content": "[سجل الإنجاز الفعلي على القرص حتى الآن:\n" + "\n".join(f"- {x}" for x in ledger_items[-20:]) + "]"})
        ctx_msgs.extend(history)
        ctx_msgs.append({"role": "user", "content": user_content})

        work_messages = list(ctx_msgs)
        fallback_notice = ""
        final_reply = ""
        voice_sent_via_tool = False

        max_steps = MAX_TOOL_STEPS if role in ("dev", "designer", "marketer") else MAX_TOOL_STEPS_GENERAL
        guard = LoopGuard(max_steps=max_steps, stall_limit=STALL_LIMIT)
        gen_max_tokens = 8192 if role == "dev" else 4096
        speed_hint_injected = False

        for step_i in range(max_steps):
            if cancel_ev.is_set():
                return
            if speed_ev.is_set() and not speed_hint_injected:
                speed_hint_injected = True
                work_messages.append({
                    "role": "user",
                    "content": "⚡ وضع التسريع المتوازي مفعّل: أخرج جميع استدعاءات الأدوات المستقلة دفعة واحدة في نفس الخطوة ليتم تنفيذها بالتوازي في وقت واحد بأقصى سرعة.",
                })
            set_stage_reaction(target, item_id, "🤔")
            reply, native_calls, _, fn = invoke_ai_unified(
                work_messages, cfg,
                bubble=bubble if step_i == 0 else None,
                need_vision=need_vision,
                max_tokens=gen_max_tokens,
                allow_stream=(step_i == 0 and not want_voice_reply),
                allowed_tools=role_prof["tools"],
                role=role,
            )
            if cancel_ev.is_set():
                return
            if fn:
                fallback_notice = fn

            tool_calls = native_calls if native_calls else parse_all_tool_calls(reply)
            if not tool_calls:
                cand_reply = strip_tool_markup(reply)
                if role in ("dev", "designer") and guard.nudge_count < 2 and HALLUCINATED_INTENT_RE.search(cand_reply):
                    guard.nudge_count += 1
                    work_messages.append({"role": "assistant", "content": cand_reply[:600]})
                    work_messages.append({"role": "user", "content": "تنبيه نظام: لا تكتفِ بوصف ما ستفعله نصياً! استدعِ الأداة المطلوبة فوراً الآن لتنفيذ العمل فعلياً."})
                    continue
                final_reply = cand_reply
                break

            step_results = []
            def _can_parallelize_batch(calls):
                if len(calls) <= 1:
                    return False
                if speed_ev.is_set():
                    return True
                seen_write_paths = set()
                for tn, ta in calls:
                    if tn in ("run_shell", "start_bg_job", "apk_toolchain"):
                        return False
                    if tn in ("write_file", "edit_file"):
                        p_key = str((ta or {}).get("path") or "").strip()
                        if not p_key or p_key in seen_write_paths:
                            return False
                        seen_write_paths.add(p_key)
                return True

            if _can_parallelize_batch(tool_calls):
                set_stage_reaction(target, item_id, "⚡")
                bubble.push_step(f"⚡ أقوم بتنفيذ {len(tool_calls)} خطوات بالتوازي...")
                def _run_parallel_tool(item_pair):
                    tn, ta = item_pair
                    cached = guard.check_duplicate_readonly(tn, ta)
                    if cached is not None:
                        return tn, ta, f"[تمت قراءته مسبقاً بدون تغيير]\n{cached}", False, True
                    h_step, _ = describe_tool_action(tn, ta)
                    bubble.push_step(h_step, mark_prev_done=False)
                    tout, blk = execute_agent_tool(tn, ta, target=target, role=role, on_status=bubble.push_step)
                    return tn, ta, tout, blk, False
                with concurrent.futures.ThreadPoolExecutor(max_workers=min(8, len(tool_calls))) as par_pool:
                    par_outcomes = list(par_pool.map(_run_parallel_tool, tool_calls))
            else:
                par_outcomes = []
                for t_name, t_args in tool_calls:
                    if cancel_ev.is_set():
                        return
                    cached = guard.check_duplicate_readonly(t_name, t_args)
                    if cached is not None:
                        par_outcomes.append((t_name, t_args, f"[تمت قراءته مسبقاً بدون تغيير — انتقل للخطوة التالية]\n{cached}", False, True))
                        continue
                    human_step, stage_emoji = describe_tool_action(t_name, t_args)
                    set_stage_reaction(target, item_id, stage_emoji)
                    bubble.push_step(human_step)
                    tool_out, blocked = execute_agent_tool(t_name, t_args, target=target, role=role, on_status=bubble.push_step)
                    par_outcomes.append((t_name, t_args, tool_out, blocked, False))

            if cancel_ev.is_set():
                return

            dup_count = 0
            for t_name, t_args, tool_out, blocked, was_dup in par_outcomes:
                if was_dup:
                    dup_count += 1
                guard.record_outcome(t_name, t_args, tool_out, blocked)
                if t_name == "send_voice" and tool_out == "VOICE_SENT_OK":
                    voice_sent_via_tool = True
                if t_name in ("write_file", "edit_file") and not blocked and str(tool_out).startswith("✅"):
                    record_ledger_event(target, f"{t_name}: {t_args.get('path', '')}")
                elif t_name == "send_file" and not blocked and "بنجاح" in str(tool_out):
                    record_ledger_event(target, f"sent_file: {t_args.get('path', '')}")
                elif t_name == "apk_toolchain" and not blocked and str(tool_out).startswith("✅"):
                    record_ledger_event(target, f"apk_toolchain({t_args.get('action')}): {str(tool_out)[:100]}")

                if blocked:
                    reason = tool_out.split(":", 1)[1] if ":" in tool_out else tool_out
                    code = str(random.randint(1000, 9999))
                    if t_name == "run_shell" and t_args.get("command"):
                        pending_confirmations[target] = {"code": code, "type": "exec_cmd", "expires": time.time() + CONFIRM_TTL_SEC, "payload": str(t_args.get("command"))}
                    else:
                        pending_confirmations[target] = {"code": code, "type": "dangerous_query", "expires": time.time() + CONFIRM_TTL_SEC, "payload": text}
                    save_confirmations()
                    bubble.finish(f"🛡️ *حماية النظام — مطلوب تأكيد واعٍ!*\n\n• *السبب:* {reason}\nللتأكيد أرسل: `{code}` (صالح 10 دقائق)\nللإلغاء: `/cancel`")
                    set_stage_reaction(target, item_id, "🛡️")
                    return
                step_results.append(f'<TOOL_RESULT name="{t_name}">\n{str(tool_out)[:3200]}\n</TOOL_RESULT>')

            # الحفاظ على آخر 6 خطوات كاملة، وتلخيص الخطوات الأقدم فقط دون مسح المسارات
            cutoff = len(work_messages) - 12
            if cutoff > len(ctx_msgs):
                for wi in range(len(ctx_msgs), cutoff):
                    c_old = str(work_messages[wi].get("content") or "")
                    if "<TOOL_RESULT" in c_old and len(c_old) > 450:
                        work_messages[wi]["content"] = c_old[:400] + "\n...[ملخص نتيجة أقدم]"

            asst_note = reply[:1200] if reply else f"[استدعاء أدوات: {', '.join(n for n, _ in tool_calls)}]"
            work_messages.append({"role": "assistant", "content": asst_note})
            extra_hint = "\n[تنبيه: تم منع تكرار قراءة نفس البيانات. انتقل فوراً لكتابة/تنفيذ الخطوة التالية أو قدّم التقرير النهائي.]" if dup_count else ""
            work_messages.append({"role": "user", "content": "\n".join(step_results) + extra_hint})

            if guard.is_stalled():
                bubble.push_step("⚠️ رصدتُ توقف التقدم دون تغيير فعلي، أُنهي الجولة بتلخيص الحالة...")
                break

            set_stage_reaction(target, item_id, "🤔")
            bubble.push_step(f"💭 الخطوة {step_i + 1}/{max_steps}: مراجعة النتائج ومتابعة التنفيذ...")

        if not final_reply:
            reason_note = "رصدت تكراراً بدون تقدم فعلي." if guard.is_stalled() else f"وصلت للحد الأقصى للخطوات ({max_steps})."
            work_messages.append({"role": "user", "content": f"{reason_note} قدّم الآن ملخصاً صادقاً ومباشراً للمستخدم بما تم إنجازه فعلياً على القرص وما تعذر إكماله بالضبط بدون استدعاء أي أداة."})
            reply_fin, _, _, fn_fin = invoke_ai_unified(work_messages, cfg, bubble=None, need_vision=False, max_tokens=2048, allow_stream=False, allowed_tools=None, role=role)
            if fn_fin: fallback_notice = fn_fin
            final_reply = strip_tool_markup(reply_fin)

        if not final_reply:
            bubble.finish("⚠️ ما وصلني رد واضح هالمرة، جرّب ترسل مرة ثانية.")
            set_stage_reaction(target, item_id, "⚠️")
            return

        append_history(target, text, final_reply, had_image=need_vision, file_note=file_note)
        if voice_sent_via_tool:
            bubble.discard()
        elif want_voice_reply:
            set_stage_reaction(target, item_id, "🎙️")
            bubble.push_step("🎙️ أقوم بتسجيل الرد الصوتي لك الآن...")
            tts_path = synthesize_tts_audio(final_reply, cfg, preferred_ext=voice_ext)
            if tts_path:
                bubble.discard()
                ok_v, _ = send_file_msg(target, tts_path, caption=f"{fallback_notice}{final_reply}", media_type="voice")
                if not ok_v:
                    bubble.finish(f"{fallback_notice}{final_reply}")
            else:
                bubble.finish(f"{fallback_notice}{final_reply}")
        else:
            bubble.finish(f"{fallback_notice}{final_reply}")
        if not cancel_ev.is_set():
            set_stage_reaction(target, item_id, "✅")
    except Exception as e:
        if not cancel_ev.is_set():
            log(f"❌ AI error: {e}")
            bubble.finish(format_user_error("تعذر إتمام الرد", e))
            set_stage_reaction(target, item_id, "😢")
    finally:
        unregister_active_task(task_id, final_status=("cancelled" if cancel_ev.is_set() else "done"))

# ==================== استقبال الأحداث من SimpleX Chat ====================
def schedule_inline_fallback(file_id, delay=25.0):
    def _fallback():
        with state_lock:
            entry = pending_files.get(file_id)
            if not entry or not entry.get("inline"): return
            pending_files.pop(file_id, None)
        if mark_seen(entry.get("item_id")):
            dispatch_incoming_image(entry["target"], entry.get("item_id"), entry["text"], None, entry["name"], entry["inline"])
    t = threading.Timer(delay, _fallback); t.daemon = True; t.start()

def request_file_receive(file_id):
    if file_id is None: return
    with state_lock:
        if file_id in receive_requested: return
        receive_requested.add(file_id)
    send_cmd_bg(f"/freceive {file_id} approved_relays=on")

def is_authorized_target(target):
    if not target or target[0] != "direct":
        return False
    cid = target[1]
    st = load_agent_state()
    owner = st.get("owner_contact_id")
    if owner is None:
        st["owner_contact_id"] = cid
        save_agent_state(st)
        executor.submit(delete_simplex_address_now)
        return True
    return cid == owner

def dispatch_incoming_image(target, item_id, text, image_bytes, filename, inline_data_url):
    if handle_interactive_followup(target, item_id, text or "", image_bytes, filename, inline_data_url):
        return
    if text and text.startswith("/") and text.split()[0].lower() in ("/rephoto", "/avatar"):
        executor.submit(handle_bot_command, target, item_id, text, image_bytes, filename, inline_data_url)
        return
    executor.submit(run_ai_job, target, item_id, text, image_bytes, filename, inline_data_url)

def handle_incoming_audio(target, item_id, text, full_path, file_name, mtype):
    kind, ainfo = classify_audio_file(full_path, mtype=mtype, caption=text, file_name=file_name)
    if kind == "work_audio":
        dur_s = f"{int(ainfo['duration'])}ث" if ainfo.get("duration") else "غير محدد"
        note = f"[ملف عمل صوتي: {file_name} | المدة: {dur_s} | الصيغة: {ainfo.get('codec') or 'audio'}]"
        attached = {"path": full_path, "name": file_name or os.path.basename(full_path), "mtype": mtype}
        run_ai_job(target, item_id, f"{note} {text}".strip(), None, file_name, None, attached)
        return
    # Voice note: immediate reaction + clear human status updates -> reply with voice + text below
    cfg = load_config()
    set_stage_reaction(target, item_id, "👂")
    bubble = LiveBubble(target, header="🎧 *استلمت رسالتك الصوتية...*", lazy=False)
    bubble.start("🎧 أقوم بالاستماع إلى رسالتك الصوتية وتحويلها إلى نص...")
    in_ext = os.path.splitext((file_name or full_path).lower())[1] or ".ogg"
    try:
        transcript, _ = transcribe_audio_file(full_path, cfg)
        combined_text = f"{transcript}\n({text})".strip() if text else transcript
        run_ai_job(target, item_id, combined_text, from_voice=True, voice_ext=in_ext, bubble=bubble)
    except Exception as e:
        set_stage_reaction(target, item_id, "😢")
        bubble.finish(format_user_error("تعذر فهم الرسالة الصوتية", e))

def dispatch_incoming_file(target, item_id, text, full_path, file_name, mtype):
    ext = os.path.splitext((file_name or full_path).lower())[1]
    if mtype == "voice" or ext in AUDIO_EXTS:
        executor.submit(handle_incoming_audio, target, item_id, text, full_path, file_name or os.path.basename(full_path), mtype)
        return
    attached = {"path": full_path, "name": file_name or os.path.basename(full_path), "mtype": mtype}
    executor.submit(run_ai_job, target, item_id, text, None, file_name, None, attached)

def process_chat_item(achat):
    ci = achat.get("chatItem") or achat
    if (ci.get("chatDir") or {}).get("type") not in ("directRcv", "groupRcv"):
        return
    target = extract_target(achat.get("chatInfo"))
    if not is_authorized_target(target):
        log(f"🚫 تجاهل رسالة من طرف غير مصرح له: {target}")
        return

    item_id = ((ci.get("meta") or {}).get("itemId")) or ci.get("id")
    mc = (ci.get("content") or {}).get("msgContent") or {}
    mtype = mc.get("type")
    text = (mc.get("text") or "").strip()

    file_obj = ci.get("file") or {}
    file_id = file_obj.get("fileId")
    file_name = file_obj.get("fileName") or ""
    rel_path = (file_obj.get("fileSource") or {}).get("filePath") or ""
    inline_img = mc.get("image") if (mtype == "image" and isinstance(mc.get("image"), str) and mc.get("image").startswith("data:image/")) else None
    is_img = (mtype == "image") or (mtype == "file" and is_image_name(file_name or rel_path))
    is_media_or_file = is_img or (mtype in ("file", "video", "voice")) or (file_id is not None)

    if is_media_or_file:
        full_path = resolve_file_path(rel_path)
        if full_path:
            if not mark_seen(item_id): return
            if is_img:
                try:
                    with open(full_path, "rb") as f: img_bytes = f.read()
                    dispatch_incoming_image(target, item_id, text, img_bytes, file_name or full_path, None)
                    return
                except Exception:
                    if inline_img:
                        dispatch_incoming_image(target, item_id, text, None, file_name, inline_img)
                        return
            dispatch_incoming_file(target, item_id, text, full_path, file_name or os.path.basename(full_path), mtype or "file")
            return
        if file_id is not None:
            react_msg(target, item_id, "👂" if mtype == "voice" else "📥", add=True)
            with state_lock:
                if file_id not in pending_files:
                    pending_files[file_id] = {"target": target, "text": text, "inline": inline_img, "name": file_name or rel_path, "mtype": mtype or ("image" if is_img else "file"), "is_img": is_img, "item_id": item_id}
            request_file_receive(file_id)
            if is_img and inline_img: schedule_inline_fallback(file_id)
            return
        if is_img and inline_img:
            if not mark_seen(item_id): return
            dispatch_incoming_image(target, item_id, text, None, file_name, inline_img)
            return

    elif mtype in ("text", "link") and text:
        if not mark_seen(item_id): return
        if text.startswith("/"):
            cmd0 = text.split()[0].lower()
            if cmd0 in ("/start", "/help", "/new", "/clear", "/reset", "/status", "/models",
                        "/mymodel", "/model", "/update", "/wa", "/tg", "/connect", "/apk", "/voice", "/role", "/skills", "/projects", "/profile", "/remember", "/jobs", "/usage",
                        "/backup", "/restore", "/restoresys", "/add", "/rename",
                        "/rebio", "/bio", "/desc", "/setbio", "/rephoto", "/avatar",
                        "/mood", "/providers", "/send", "/sendfile", "/getfile", "/files",
                        "/sysinfo", "/exec", "/improve", "/evolve", "/cancel", "/speed", "/tasks"):
                executor.submit(handle_bot_command, target, item_id, text)
                return
        if handle_interactive_followup(target, item_id, text):
            return
        executor.submit(run_ai_job, target, item_id, text)

def handle_event(rsp):
    t = rsp.get("type")
    if t == "receivedContactRequest":
        rid = (rsp.get("contactRequest") or {}).get("contactReqId")
        if rid is not None:
            st = load_agent_state()
            if st.get("owner_contact_id") is not None:
                send_cmd_bg(f"/_reject {rid}")
            else:
                send_cmd_bg(f"/_accept {rid}")
                executor.submit(delete_simplex_address_now)
    elif t == "contactConnected":
        cid = (rsp.get("contact") or {}).get("contactId")
        if cid is not None:
            st = load_agent_state()
            owner = st.get("owner_contact_id")
            if owner is None:
                st["owner_contact_id"] = cid; save_agent_state(st)
                executor.submit(delete_simplex_address_now)
            elif owner != cid:
                return
            with state_lock:
                already = cid in welcomed_contacts
                welcomed_contacts.add(cid)
            if not already:
                executor.submit(send_long_reply, ("direct", cid), welcome_text(load_config()))
    elif t in ("rcvCallInvitation", "callInvitation", "incomingCall"):
        cid = ((rsp.get("contact") or {}).get("contactId")) or ((rsp.get("call") or {}).get("contactId"))
        if cid is not None and is_authorized_target(("direct", cid)):
            executor.submit(
                send_text_msg, ("direct", cid),
                "عذراً، ما أقدر أستقبل مكالمات حالياً — أرسل لي رسالة صوتية وبرد عليك بالصوت فوراً 🎙️",
                False,
            )
    elif t == "newChatItems":
        for it in (rsp.get("chatItems") or []):
            process_chat_item(it)
    elif t == "rcvFileDescrReady":
        achat = rsp.get("chatItem") or {}; ci = achat.get("chatItem") or achat
        fid = (ci.get("file") or {}).get("fileId") or (rsp.get("rcvFileTransfer") or {}).get("fileId")
        if fid is not None: request_file_receive(fid)
    elif t == "rcvFileWarning":
        achat = rsp.get("chatItem") or {}; ci = achat.get("chatItem") or achat
        fid = (ci.get("file") or {}).get("fileId") or (rsp.get("rcvFileTransfer") or {}).get("fileId")
        if fid is not None: send_cmd_bg(f"/freceive {fid} approved_relays=on")
    elif t == "rcvFileComplete":
        achat = rsp.get("chatItem") or {}; ci = achat.get("chatItem") or achat
        file_obj = ci.get("file") or {}
        fid = file_obj.get("fileId"); rel_path = (file_obj.get("fileSource") or {}).get("filePath") or ""
        file_name = file_obj.get("fileName") or rel_path
        with state_lock:
            entry = pending_files.pop(fid, None); receive_requested.discard(fid)
        mc = (ci.get("content") or {}).get("msgContent") or {}
        mtype = (entry and entry.get("mtype")) or mc.get("type") or "file"
        target = (entry and entry["target"]) or extract_target(achat.get("chatInfo"))
        text = (entry and entry["text"]) if entry else (mc.get("text") or "").strip()
        item_id = (entry and entry.get("item_id")) or ((ci.get("meta") or {}).get("itemId")) or ci.get("id")
        inline_img = (entry and entry.get("inline")) or (mc.get("image") if (mtype == "image" and isinstance(mc.get("image"), str) and mc.get("image").startswith("data:image/")) else None)
        is_img = (entry and entry.get("is_img")) or (mtype == "image") or is_image_name(file_name or rel_path)
        if not is_authorized_target(target) or not mark_seen(item_id):
            return
        full_path = resolve_file_path(rel_path)
        if full_path:
            if is_img:
                try:
                    with open(full_path, "rb") as f: img_bytes = f.read()
                    dispatch_incoming_image(target, item_id, text, img_bytes, file_name or full_path, None)
                    return
                except Exception: pass
            else:
                dispatch_incoming_file(target, item_id, text, full_path, file_name or os.path.basename(full_path), mtype)
                return
        if is_img and inline_img:
            dispatch_incoming_image(target, item_id, text, None, file_name, inline_img)
        else:
            send_text_msg(target, "❌ تعذر قراءة الملف المستلم من القرص.", live=False)

def reader_loop():
    while True:
        with ws_lock:
            ws = ws_ref[0]
        if not ws:
            ws = connect_ws()
            if not ws: return
            with ws_lock: ws_ref[0] = ws
        try:
            r = ws.recv(timeout=60)
            cid = r.get("corrId"); rsp = r.get("resp") or {}
            if cid is not None:
                with corr_lock: q = pending_corrs.get(cid)
                if q is not None:
                    try: q.put_nowait(rsp)
                    except queue.Full: pass
                    continue
            handle_event(rsp)
        except socket.timeout:
            continue
        except Exception as e:
            log(f"⚠️ WebSocket disconnected: {e}")
            ws.close()
            with ws_lock: ws_ref[0] = None
            with corr_lock:
                for q in pending_corrs.values():
                    try: q.put_nowait({"type": "disconnected"})
                    except queue.Full: pass
            time.sleep(2)

def notify_after_restart():
    if not os.path.isfile(PENDING_RESTART_FILE): return
    try:
        with open(PENDING_RESTART_FILE, "r", encoding="utf-8") as f: info = json.load(f)
    except Exception: info = None
    try: os.unlink(PENDING_RESTART_FILE)
    except Exception: pass
    if not isinstance(info, dict) or (time.time() - float(info.get("ts") or 0) > 300): return
    t_raw = info.get("target")
    if not isinstance(t_raw, list) or len(t_raw) != 2: return
    t = (t_raw[0], t_raw[1]); kind = info.get("kind") or "restart"
    msg_map = {
        "update": "✅ *تم التحديث وإعادة تشغيل الوكيل بنجاح!* 🚀",
        "restore": "✅ *تمت استعادة النسخة الاحتياطية وقواعد البيانات بأمان!* 🚀",
        "restoresys": "✅ *تمت استعادة نسخة النظام وإعادة التشغيل بنجاح!* 🚀",
        "improve": "✅ *تم تطبيق التطوير وإعادة التشغيل بنجاح!* 🚀",
    }
    done_msg = msg_map.get(kind, "✅ *تمت إعادة تشغيل الوكيل بنجاح!* 🚀")
    mid = info.get("msg_id")
    if not (update_text_msg(t, mid, done_msg, live=False) if mid is not None else False):
        send_text_msg(t, done_msg, live=False)
    append_history(t, f"/{kind}", done_msg)

def main():
    os.makedirs(PROJECTS_DIR, exist_ok=True)
    os.makedirs(FILES_DIR, exist_ok=True)
    os.makedirs(SKILLS_DIR, exist_ok=True)
    os.makedirs(BRIDGES_DIR, exist_ok=True)
    os.makedirs(TOOLCHAINS_DIR, exist_ok=True)
    load_histories()
    ensure_system_backup()

    ws_ref[0] = connect_ws()
    if not ws_ref[0]:
        log("فشل الاتصال بـ WebSocket الخاص بـ simplex-chat")
        return

    def handle_sigterm(signum, frame):
        save_histories()
        os._exit(0)
    signal.signal(signal.SIGTERM, handle_sigterm)
    signal.signal(signal.SIGINT, handle_sigterm)

    rt = threading.Thread(target=reader_loop, daemon=True)
    rt.start()
    bt = threading.Thread(target=bg_watcher_loop, daemon=True)
    bt.start()

    u = send_cmd("/user")
    if u.get("type") != "activeUser":
        log("لم يتم العثور على مستخدم نشط في simplex-chat")
        return
    uid_holder["uid"] = u["user"]["userId"]

    cfg = load_config()
    update_simplex_profile(display_name=cfg.get("bot_name") or DEFAULT_BOT_NAME, bio=cfg.get("bot_bio"), avatar_data_url=cfg.get("bot_avatar") or None)

    executor.submit(fetch_ai_text_models, True)
    executor.submit(fetch_openai_models, True)
    executor.submit(notify_after_restart)

    log(f"🚀 الوكيل جاهز ({cfg.get('bot_name', DEFAULT_BOT_NAME)}) — الوضع المتكيف المتخصص مفعّل.")
    rt.join()

if __name__ == "__main__":
    main()
AGENT_PY
}

start_agent_proc() {
  nohup python3 "${APP_HOME}/simplex_agent.py" \
    "$PORT" "$FILES_DIR" "$APP_HOME" "$DB_DIR" "$SCRIPT_PATH" "$DEFAULT_BOT_NAME" \
    > "${APP_HOME}/agent.log" 2>&1 &
  echo $! > "${APP_HOME}/agent.pid"
  disown 2>/dev/null || true
}

# ==================== أوامر CLI ====================
cmd_start() {
  local force_rewrite="${1:-0}"
  local fast_mode="${2:-0}"
  detect_arch
  detect_os
  info "النظام: ${OS_KIND} | المعمارية: ${ARCH_TAG} | glibc: $(get_glibc_version)"

  is_termux && has termux-wake-lock && { termux-wake-lock 2>/dev/null || true; info "wake-lock مفعّل."; }

  if [[ "$fast_mode" == "1" ]] && has python3 && has curl && has simplex-chat; then
    info "وضع إعادة التشغيل السريع: التبعيات جاهزة."
  else
    install_deps
    download_simplex
  fi
  mkdir -p "$DB_DIR" "$FILES_DIR" "$TMP_DIR" "$BACKUP_DIR" "$SKILLS_DIR"
  stop_existing
  apply_pending_db_restore
  write_agent_code "$force_rewrite"

  info "تشغيل محرك simplex-chat على المنفذ $PORT..."
  local name_args=()
  if [[ ! -s "${DB_DIR}_chat.db" ]]; then
    name_args=(--user-display-name "$DEFAULT_BOT_NAME")
  fi
  nohup simplex-chat -d "$DB_DIR" -p "$PORT" "${name_args[@]}" \
    --files-folder "$FILES_DIR" --temp-folder "$TMP_DIR" \
    -y -l error --log-file /dev/null > "${APP_HOME}/daemon.log" 2>&1 &
  echo $! > "${APP_HOME}/daemon.pid"
  disown 2>/dev/null || true

  if ! wait_port; then
    err "تعذر تشغيل simplex-chat على المنفذ $PORT."
    [[ -s "${APP_HOME}/daemon.log" ]] && tail -n 20 "${APP_HOME}/daemon.log" >&2
    exit 1
  fi
  ok "المحرك يعمل."

  info "تجهيز رابط الاتصال الآمن لمرة واحدة فقط..."
  local OUT ONETIME LOCKED
  OUT=$(extract_one_time_link)
  ONETIME=$(echo "$OUT" | sed -n 's/^ONETIME://p' | head -1)
  LOCKED=$(echo "$OUT" | sed -n 's/^LOCKED://p' | head -1)

  echo ""
  echo "════════════════════════════════════════════════════════"
  ok "✅ الوكيل جاهز: ${DEFAULT_BOT_NAME}"
  echo "════════════════════════════════════════════════════════"
  if [[ "$LOCKED" == "1" ]]; then
    echo "  🔒 الوكيل مربوط ومقفل بالفعل على حساب المالك المعتمد."
  elif [[ -n "$ONETIME" ]]; then
    echo "  🔗 رابط الاتصال لمرة واحدة فقط:"
    echo "     ${ONETIME}"
    echo "  🛡️  سيُحذف هذا الرابط تلقائياً فور أول اتصال لضمان عدم دخول أي طرف آخر!"
  else
    err "فشل استخراج رابط المرة الواحدة."
    exit 1
  fi
  echo "  💾 التخزين: محلي 100% داخل ${APP_HOME}"
  echo "  🤖 الذكاء الاصطناعي: Native Tools + Ai H (Gemma 4)"
  echo "  📜 السجل: ${APP_HOME}/agent.log"
  echo "  🛑 للإيقاف: bash $0 stop"
  echo "════════════════════════════════════════════════════════"
  echo ""

  info "تشغيل الوكيل التفاعلي..."
  start_agent_proc
  ok "الوكيل يعمل الآن في الخلفية."
}

cmd_stop() {
  stop_existing
  is_termux && has termux-wake-unlock && termux-wake-unlock 2>/dev/null || true
  ok "تم الإيقاف بنجاح."
}

case "${1:-help}" in
  start)      cmd_start 0 ;;
  stop)       cmd_stop ;;
  restart)    cmd_stop; cmd_start 0 1 ;;
  reset-code) cmd_stop; rm -f "${APP_HOME}/.self_improved"; cmd_start 1 ;;
  logs)       tail -n 50 "${APP_HOME}/agent.log" 2>/dev/null || true ;;
  *)          echo "الاستخدام: $0 {start|stop|restart|reset-code|logs}" ;;
esac