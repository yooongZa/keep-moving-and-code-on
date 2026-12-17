# Third-party software · 외부 소프트웨어

The source tree contains build scripts. A portable build downloads the following components and verifies SHA-256 digests in [dependencies.sh](release/dependencies.sh). Preserve each component’s license and notices with redistributed binaries.

공개 소스에 포함된 [빌드 스크립트](release/dependencies.sh)는 아래 파일을 내려받아 SHA-256으로 무결성을 확인합니다. 실행 파일을 재배포할 때는 각 구성 요소의 라이선스와 고지를 함께 제공합니다.

| Component · 구성 요소 | Use · 용도 | Source and license · 출처와 라이선스 |
| --- | --- | --- |
| CPython 3.12.16 | Local task events and timers · 작업 신호와 타이머 | [Astral python-build-standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215) · [Python license](https://docs.python.org/3.12/license.html) |
| OpenSSL | Included in the Python runtime · Python 실행 파일에 포함 | [OpenSSL](https://github.com/openssl/openssl) · [Apache 2.0](https://www.apache.org/licenses/LICENSE-2.0) |
| Sparkle 2.11.0 | App updates · 앱 업데이트 | [Sparkle](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0) · [License and external notices](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE) |

Codex, Claude Code, Antigravity and Gemini CLI are optional integrations. The app does not include these tools.

Codex, Claude Code, Antigravity, Gemini CLI는 사용자가 따로 설치한 경우에 연동할 수 있습니다.
