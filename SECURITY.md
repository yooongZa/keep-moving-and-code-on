# Security and privacy · 보안과 개인정보

## Report privately

Open this repository’s **Security → Report a vulnerability** form. Include the app version, Mac model, macOS version, steps to reproduce, expected behavior and impact. Replace names and credentials with examples. If the form is unavailable, open an issue asking for a private contact and keep all details private. [GitHub reporting guide](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately)

## 비공개 신고

저장소의 **Security → Report a vulnerability**에서 앱 버전, Mac 모델, macOS 버전, 재현 순서, 예상 동작과 영향을 알려 주세요. 계정 이름과 인증 정보는 예시 값으로 바꿔 주세요. 신고 메뉴가 보이지 않으면 공개 이슈에는 비공개 연락 방법만 문의해 주세요. [GitHub 안내](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately)

## On your Mac · Mac에 저장되는 정보

| Location · 위치 | Contents · 내용 |
| --- | --- |
| App preferences · 앱 설정 | Hotspot name and security type, options · 핫스팟 이름과 보안 방식, 사용자가 선택한 옵션 |
| `~/Library/Application Support/HotspotSwitch` | Hotspot switching state and recent events · 핫스팟 전환 상태와 최근 동작 |
| `~/Library/Application Support/Codex-Amphetamine/state.json` | Hashed task identifiers, process IDs, a hash of the process start time and executable name, last activity, expiry, hook verification status, timers and settings · 해시 처리한 작업 식별자, 프로세스 번호, 시작 시각과 실행 파일 이름의 해시, 마지막 활동 시각, 만료 시각, 도구별 신호 확인 상태, 타이머와 설정 |

The app keeps the departure Wi-Fi name and security type in memory only, so it can restore the connection if switching to the hotspot fails. It does not write these details to disk.

앱은 핫스팟 전환에 실패했을 때 바로 다시 연결할 수 있도록 출발지 Wi-Fi의 이름과 보안 방식을 메모리에만 잠시 보관합니다. 이 정보는 파일에 기록하지 않습니다.

Hooks read task events locally. The bridge stores no prompts, responses, command text or tool output. Existing settings are backed up beside each edited file as hidden `.bak` files. Those backups may contain unrelated private settings and can remain after removal. Review them locally. Keep settings, backups, raw logs and QR links out of issue reports.

작업 감지 스크립트는 Mac에서 작업 신호를 읽으며 질문과 답변, 명령 본문과 도구 출력을 저장하지 않습니다. 도구 설정 파일을 수정하기 전에 같은 폴더에 숨김 파일로 백업합니다. 확장자는 `.bak`입니다. 이 파일에는 다른 설정과 비밀 정보가 남을 수 있으며 연동을 해제한 다음에도 보관됩니다. 설정 파일, 백업, 원본 로그와 QR 링크는 공개 이슈에 올리지 마세요.

The app checks connectivity with [Apple](https://captive.apple.com/hotspot-detect.html). Location access lets it read Wi-Fi names. Accessibility access is optional and permits the app to control the Mac through the Wi-Fi menu. Only enable it if needed. The system power service handles short-lived requests from the active login session. It receives no prompt data.

앱은 [Apple의 연결 확인 페이지](https://captive.apple.com/hotspot-detect.html)에 접속해 인터넷 연결을 확인합니다. 위치 접근은 Wi-Fi 이름을 읽는 데 씁니다. 선택 사항인 손쉬운 사용 권한을 허용하면 앱이 Mac을 제어할 수 있습니다. Wi-Fi 메뉴 직접 제어가 필요할 때만 켜세요. 전원 서비스는 현재 로그인한 사용자의 잠자기 방지 요청을 일정 시간만 유지하며 프롬프트는 받지 않습니다.
