# ComfyUI RunPod 커스텀 이미지

## 포함된 것
- CUDA 13.2 + PyTorch 2.15(cu132), comfy-kitchen[cublas] (Blackwell에서 NVFP4 가속)
- SageAttention 2 (A100 / RTX 4090 / RTX 5090·PRO 4500 대상으로 빌드)
- ComfyUI 최신 + ComfyUI-Manager(공식 pip 버전, `--enable-manager`)
- 커스텀 노드: `files/custom_nodes.txt` 목록 (ComfyUI-RunpodDirect, Civicomfy, ComfyUI-GGUF)
- JupyterLab(bash 터미널, 경로 표시), Hugging Face CLI(`hf`)
- 도구: ffmpeg, aria2, git-lfs, tmux, htop, nvtop, rsync
- 글로벌 볼륨 자동 인식: 모델은 글로벌 볼륨, 나머지는 네트워크 볼륨에 저장
- 빌드할 때마다 ComfyUI(master)와 커스텀 노드를 최신으로 받아옴 — Actions에서 다시 실행하면 업데이트

## 1. GitHub 준비
1. 새 저장소를 만들고 이 폴더의 파일을 그대로 올립니다 (`.github` 폴더 포함).
2. Docker Hub → Account settings → Personal access tokens에서 Read & Write 토큰 생성
3. GitHub 저장소 → Settings → Secrets and variables → Actions에 등록
   - `DOCKERHUB_USERNAME`: Docker Hub 아이디
   - `DOCKERHUB_TOKEN`: 위에서 만든 토큰
4. main 브랜치에 올리면 Actions 탭에서 빌드가 시작됩니다 (첫 빌드 30~90분 예상).

## 2. RunPod 템플릿
- Container Image: `아이디/comfyui-runpod:latest` (안정적으로 쓰려면 숫자 태그 사용)
- Container Disk: 30GB 이상
- Volume Mount Path: `/workspace`
- HTTP 포트: `8188, 8888` / TCP 포트: `22`
- 환경변수 (RunPod Secrets에 저장 후 `{{ RUNPOD_SECRET_이름 }}` 형태로 연결 권장)
  - `JUPYTER_PASSWORD`: Jupyter 접속 비밀번호 (꼭 설정)
  - `HF_TOKEN`: Hugging Face 토큰
  - `CIVITAI_API_KEY`: Civitai API 키 (Civicomfy가 자동 인식)
  - `COMFY_DATA_DIR`: input·output·user(와 기존 방식의 models) 폴더의 상위 경로
    (기본 `/workspace/runpod-slim/ComfyUI`, 글로벌 볼륨만 붙였을 때는 `/workspace/ComfyUI`)
  - `COMFY_MODELS_DIR`: 모델 폴더를 직접 지정 (선택, 보통은 비워둠)
  - `GLOBAL_VOLUME_PATH`: 글로벌 볼륨 경로를 직접 지정 (선택, 마운트 경로를 바꿨을 때만)
  - `COMFY_EXTRA_NETWORK_MODELS`: `1`(기본) 네트워크 볼륨의 예전 모델 폴더도 함께 표시 / `0` 끔
  - `COMFYUI_ARGS`: ComfyUI 추가 실행 옵션 (선택)
  - `COMFYUI_SAGE_ATTENTION`: `1`(기본) 켬 / `0` 끔 — 4090 + Qwen Edit처럼 이미지가 검게 나올 때 `0`
- Pod 배포 시 CUDA 버전 필터를 13.2 이상으로 설정

## 3. 폴더 구조 (Pod를 켤 때 자동으로 판단)
코드와 파이썬 환경은 항상 `/opt/ComfyUI`, `/opt/venv` (컨테이너 디스크, 빠름)에 있습니다.

| Pod에 붙인 저장소 | 모델(`models`) | `input`·`output`·`user` |
|---|---|---|
| 네트워크 볼륨만 (기존) | `$COMFY_DATA_DIR/models` | `$COMFY_DATA_DIR` |
| 네트워크 볼륨 + 글로벌 볼륨 (권장) | `/workspace-global/ComfyUI/models` | 네트워크 볼륨 `$COMFY_DATA_DIR` |
| 글로벌 볼륨만 | `/workspace/ComfyUI/models` | `/workspace/ComfyUI` |

- 글로벌 볼륨은 데이터센터에 묶이지 않으므로, 4090·5090 자리가 있는 아무 지역에서나 같은 모델을 쓸 수 있습니다.
- 글로벌 볼륨은 권한 비트·파일 잠금·원자적 rename을 지원하지 않습니다. 그래서 ComfyUI와 파이썬 환경은
  이미지 안에 두고, 글로벌 볼륨에는 모델만 둡니다. 글로벌 볼륨만 붙였을 때는 Hugging Face 캐시와
  ComfyUI DB를 컨테이너 디스크에 둡니다.
- 런팟 공식 ComfyUI 템플릿에서 보이는 "Unsupported volume type" 경고는 이 이미지에는 해당하지 않습니다.
- 지금 Pod의 상태 보기: 터미널에서 `comfy-storage`

### 기존 네트워크 볼륨 모델을 글로벌 볼륨으로 옮기기
1. Storage에서 글로벌 볼륨을 만들고, Pod 배포 화면에서 네트워크 볼륨과 글로벌 볼륨을 **둘 다** 붙입니다
   (글로벌 볼륨 마운트 경로는 기본값 그대로 두면 `/workspace-global`로 자동 이동).
2. 옮기는 동안에도 네트워크 볼륨의 예전 모델이 ComfyUI에 함께 보입니다.
3. 터미널에서 `comfy-move-models --dry`로 확인 후 `comfy-move-models` 실행
   (끊겨도 다시 실행하면 이어서 복사, 원본은 지우지 않음). 비싼 GPU 대신 싼 Pod에서 해도 됩니다.
4. 모델이 잘 보이면 `COMFY_EXTRA_NETWORK_MODELS=0`을 넣거나 네트워크 볼륨의 `models` 폴더를 지웁니다.

### 글로벌 볼륨 요금 메모
- 모든 글로벌 볼륨 합산 100GB까지 무료, 초과분은 GB당 월 $0.09
- 요청 수 요금이 별도로 붙음 (쓰기·목록 1,000건당 $0.005 / 읽기 1,000건당 $0.0005)
- 쓰기는 네트워크 볼륨보다 느릴 수 있음 → 결과 이미지는 네트워크 볼륨(`output`)에 저장되는 권장 구성이 유리

## 4. 첫 실행 확인
- 로그에 comfy-kitchen 백엔드가 `cuda`로 표시되는지 (Blackwell GPU)
- 로그에 SageAttention 사용 문구가 나오는지
- 터미널: `python -c "import torch, sageattention; print(torch.__version__)"`
- 로그 첫 부분의 `=== 저장소: ... ===`, `=== 모델 폴더: ... ===` 줄이 의도한 대로인지

## 참고
- 매니저로 설치한 커스텀 노드는 Pod를 끄면 사라집니다. 계속 쓸 노드는
  `files/custom_nodes.txt`에 주소를 추가하고 다시 빌드하세요.
- 특정 모델에서 결과가 검게 나오는 등 이상하면 SageAttention이 원인일 수 있습니다.
  Pod를 끄지 않고 Jupyter 터미널에서 바로 바꿀 수 있습니다.
  - `comfy-sage off` : 끄고 ComfyUI 재시작 (몇 초 뒤 브라우저 새로고침)
  - `comfy-sage on`  : 다시 켜고 재시작
  - `comfy-sage`     : 현재 상태 확인 / `comfy-restart` : 설정 그대로 재시작
  - 터미널에서 바꾼 값은 Pod를 다시 켜면 `COMFYUI_SAGE_ATTENTION` 값으로 돌아갑니다.
