#!/usr/bin/env bash
# Pod 시작 시 실행: 저장소 감지·연결 → SSH → Jupyter → ComfyUI
set -u

COMFY=/opt/ComfyUI

# 0) RunPod가 부여한 이름 없는 그룹 ID 등록
#    (터미널을 열 때 "groups: cannot find name for group ID ..." 경고 제거)
for gid in $(id -G); do
    getent group "$gid" >/dev/null 2>&1 || groupadd -g "$gid" "hostgroup$gid" 2>/dev/null || true
done

# 1) 저장소 감지 — 글로벌 볼륨이 붙어 있으면 모델은 글로벌 볼륨에서 읽음
#    글로벌 볼륨은 파일 권한 비트를 저장하지 못하므로 chmod가 먹히는지로 구별
no_perm_bits() {
    local f="$1/.rp_permtest_$$" m1 m2
    [ -d "$1" ] || return 1
    : > "$f" 2>/dev/null || return 1
    chmod 600 "$f" 2>/dev/null; m1="$(stat -c %a "$f" 2>/dev/null)"
    chmod 755 "$f" 2>/dev/null; m2="$(stat -c %a "$f" 2>/dev/null)"
    rm -f "$f" 2>/dev/null
    [ "$m1" != "600" ] || [ "$m2" != "755" ]
}

GLOBAL=""
if [ -n "${GLOBAL_VOLUME_PATH:-}" ]; then
    GLOBAL="$GLOBAL_VOLUME_PATH"                 # 직접 지정한 경로
elif mountpoint -q /workspace-global 2>/dev/null; then
    GLOBAL=/workspace-global                     # 네트워크 볼륨 + 글로벌 볼륨
elif mountpoint -q /workspace 2>/dev/null && no_perm_bits /workspace; then
    GLOBAL=/workspace                            # 글로벌 볼륨만 붙임
fi

if [ -z "$GLOBAL" ]; then
    MODE="네트워크 볼륨/볼륨 디스크만 사용 (기존 방식)"
    DATA="${COMFY_DATA_DIR:-/workspace/runpod-slim/ComfyUI}"
    MODELS="${COMFY_MODELS_DIR:-$DATA/models}"
elif [ "$GLOBAL" = "/workspace" ]; then
    MODE="글로벌 볼륨만 사용 (/workspace)"
    DATA="${COMFY_DATA_DIR:-/workspace/ComfyUI}"
    MODELS="${COMFY_MODELS_DIR:-$GLOBAL/ComfyUI/models}"
    # 글로벌 볼륨은 심볼릭 링크·파일 잠금이 불완전 → Hugging Face 캐시와 DB는 컨테이너 디스크에
    export HF_HOME=/root/.cache/huggingface
    COMFY_DB_ARGS="--database-url sqlite:////root/.local/share/comfyui/comfyui.db"
    mkdir -p /root/.local/share/comfyui
else
    MODE="네트워크 볼륨(/workspace) + 글로벌 볼륨($GLOBAL)"
    DATA="${COMFY_DATA_DIR:-/workspace/runpod-slim/ComfyUI}"
    MODELS="${COMFY_MODELS_DIR:-$GLOBAL/ComfyUI/models}"
fi

echo "=== 저장소: $MODE ==="
echo "=== 모델 폴더: $MODELS ==="
echo "=== 입력·출력·사용자설정 폴더: $DATA ==="

# 2) 모델 → $MODELS, 입력·출력·사용자설정 → $DATA 로 연결
#    → RunpodDirect, Civicomfy, 매니저가 받는 모델도 자동으로 $MODELS에 저장됨
link_dir() {   # link_dir <ComfyUI 안 폴더 이름> <실제 저장 위치>
    local name="$1" target="$2"
    mkdir -p "$target"
    if [ -d "$COMFY/$name" ] && [ ! -L "$COMFY/$name" ]; then
        # 이미지 기본 폴더 구조(빈 하위 폴더)만 복사, 기존 파일은 덮어쓰지 않음
        cp -r --update=none "$COMFY/$name/." "$target/" 2>/dev/null || true
        rm -rf "$COMFY/$name"
    fi
    ln -sfn "$target" "$COMFY/$name"
}
link_dir models "$MODELS"
for d in input output user; do link_dir "$d" "$DATA/$d"; done

# 3) 모델을 글로벌 볼륨으로 옮기는 중이면 네트워크 볼륨의 예전 모델 폴더도 같이 보이게 함
#    (다 옮긴 뒤에는 COMFY_EXTRA_NETWORK_MODELS=0 으로 끄거나 예전 폴더를 지우면 됨)
EXTRA="$COMFY/extra_model_paths.yaml"
rm -f "$EXTRA"
if [ "$MODELS" != "$DATA/models" ] && [ "${COMFY_EXTRA_NETWORK_MODELS:-1}" = "1" ] \
   && [ -d "$DATA/models" ] && [ -n "$(ls -A "$DATA/models" 2>/dev/null)" ]; then
    {
        echo "network_volume:"
        echo "  base_path: $DATA/models"
        for sub in "$DATA/models"/*/; do
            [ -d "$sub" ] || continue
            n="$(basename "$sub")"
            echo "  $n: $n"
        done
    } > "$EXTRA"
    echo "=== 네트워크 볼륨의 예전 모델 폴더도 함께 사용: $DATA/models ==="
fi

# 터미널 도구(comfy-storage, comfy-move-models)가 쓸 경로 저장
export COMFY_STORAGE_MODE="$MODE" COMFY_RESOLVED_MODELS="$MODELS" \
       COMFY_RESOLVED_DATA="$DATA" COMFY_GLOBAL_VOLUME="$GLOBAL"

# 4) 환경변수(HF_TOKEN 등)를 SSH 접속 세션에서도 쓸 수 있게 저장
export -p | grep -E 'declare -x (HF_|CIVITAI_|COMFY|RUNPOD_)' > /etc/rp_env.sh || true

# 5) SSH (RunPod 계정에 공개키를 등록해두면 PUBLIC_KEY로 전달됨)
if [ -n "${PUBLIC_KEY:-}" ]; then
    mkdir -p /root/.ssh /run/sshd
    echo "$PUBLIC_KEY" >> /root/.ssh/authorized_keys
    chmod 700 /root/.ssh && chmod 600 /root/.ssh/authorized_keys
    rm -f /etc/ssh/ssh_host_* && ssh-keygen -A >/dev/null
    /usr/sbin/sshd && echo "=== SSH 시작 ==="
fi

# 6) JupyterLab (포트 8888) — /workspace에서 실행해야 새 터미널도 /workspace에서 시작
#    기본: 로그인 없이 실행. JUPYTER_PASSWORD는 RunPod의 Ready 확인용으로만 넣어도 됨
#    로그인을 켜려면 JUPYTER_REQUIRE_LOGIN=1 + JUPYTER_PASSWORD
if [ "${JUPYTER_ENABLE:-1}" = "1" ]; then
    if [ "${JUPYTER_REQUIRE_LOGIN:-0}" = "1" ] && [ -n "${JUPYTER_PASSWORD:-}" ]; then
        echo "=== Jupyter 비밀번호 로그인 사용 ==="
        ( cd /workspace && jupyter lab --IdentityProvider.token="$JUPYTER_PASSWORD" ) &
    else
        echo "=== Jupyter 로그인 없이 실행 ==="
        ( cd /workspace && jupyter lab --IdentityProvider.token="" \
            --PasswordIdentityProvider.hashed_password="" ) &
    fi
fi

# 7) ComfyUI (포트 8188) — 꺼지면 5초 뒤 자동 재시작
# RunPod 콘솔에서 링크로 열 때 생기는 403(교차 사이트 차단)을 끄기 위해 CORS 옵션 사용.
# 허용 출처는 이 Pod 자신의 주소로만 제한. 끄려면 COMFYUI_ALLOW_CROSS_SITE=0
CORS_ARGS=""
if [ "${COMFYUI_ALLOW_CROSS_SITE:-1}" = "1" ]; then
    if [ -n "${RUNPOD_POD_ID:-}" ]; then
        CORS_ARGS="--enable-cors-header https://${RUNPOD_POD_ID}-8188.proxy.runpod.net"
    else
        CORS_ARGS="--enable-cors-header"
    fi
    echo "=== ComfyUI 교차 사이트 차단 해제: $CORS_ARGS ==="
fi

# 매니저 화면: 기본은 예전(레거시) 화면 — 메뉴에 Restart 버튼이 있음
# 새 화면을 쓰려면 MANAGER_LEGACY_UI=0
MANAGER_ARGS="--enable-manager"
if [ "${MANAGER_LEGACY_UI:-1}" = "1" ]; then
    MANAGER_ARGS="--enable-manager --enable-manager-legacy-ui"
fi

# SageAttention: 기본 켜짐. 끄려면 템플릿 환경변수 COMFYUI_SAGE_ATTENTION=0
# 실행 중에는 터미널에서 `comfy-sage off` / `comfy-sage on` 으로 바꿀 수 있음
# (그 설정은 /tmp/comfy_sage 에 저장되어 Pod를 다시 켜면 환경변수 값으로 돌아감)
SAGE_FILE=/tmp/comfy_sage
[ -f "$SAGE_FILE" ] || echo "${COMFYUI_SAGE_ATTENTION:-1}" > "$SAGE_FILE"

if [ "${COMFYUI_AUTOSTART:-1}" = "1" ]; then
    (
        cd "$COMFY"
        while true; do
            SAGE_ARGS=""
            if [ "$(cat "$SAGE_FILE" 2>/dev/null)" = "1" ]; then
                SAGE_ARGS="--use-sage-attention"
                echo "=== SageAttention: 켜짐 ==="
            else
                echo "=== SageAttention: 꺼짐 (PyTorch 기본 attention) ==="
            fi
            python main.py --listen 0.0.0.0 --port 8188 \
                $MANAGER_ARGS $SAGE_ARGS \
                $CORS_ARGS ${COMFY_DB_ARGS:-} ${COMFYUI_ARGS:-}
            echo "=== ComfyUI 종료됨, 3초 후 재시작 ==="
            sleep 3
        done
    ) 2>&1 | tee -a /var/log/comfyui.log &
fi

sleep infinity
