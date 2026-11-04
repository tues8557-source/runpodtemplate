"""SageAttention setup.py를 현재 PyTorch에 맞게 보정.

- PyTorch 2.15 확장 모듈의 기본 표준은 C++20인데 SageAttention은 C++17로 고정돼 있음
- GPU 없는 빌드 서버용 아키텍처 지정은 원본이 TORCH_CUDA_ARCH_LIST를 직접 읽으므로 보정 불필요
"""
import ast

path = "setup.py"
src = open(path, encoding="utf-8").read()
target = '"-std=c++17"'

if target not in src:
    print("[patch_sage] C++17 지정을 찾지 못해 원본 그대로 진행합니다.")
else:
    src = src.replace(target, '"-std=c++20"')
    ast.parse(src)  # 고친 결과가 문법에 맞는지 확인
    open(path, "w", encoding="utf-8").write(src)
    print("[patch_sage] setup.py를 C++20으로 보정 완료")
