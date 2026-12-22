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

## Codex recovery and approval · Codex 작업 복구와 승인

Version 3.5.2 tracks work through local hooks. The release installer targets Apple silicon MacBooks on macOS 26 or later. Codex detection is off by default for new users. When you first connect Codex, review and approve this app’s commands in Codex. Routine updates retain those commands. Review them again if the commands or their approval status change.

Open Codex Settings → Hooks → User configuration. Use “Trust all” only if KEEP MOVING AND CODE ON suggests it and the list contains only this app’s six hooks. Otherwise, expand each entry and trust only the exact command for `codex_awake.py` inside `KEEP MOVING AND CODE ON.app`. “Hook 1” indicates position within an event.

With Codex connected, opening Automatic task detection settings or the last screen of Show Guide Again refreshes approval status. Changes to `hooks.json` or `config.toml` while either screen is open trigger the same check. It reads no session history and saves no “Trust all” recommendation. A short task verifies actual start and end signals separately.

With Codex detection enabled, the app checks `~/.codex/sessions/` once when you connect Codex, launch the app (including after updates) or choose Recheck connections. It recovers ongoing tasks from main Codex desktop and CLI sessions modified in the last two hours. The app does not poll history. Waking the Mac or opening the menu does not trigger a history check. Recovery preserves the original activity time and cannot verify a hook by itself. Disabling Codex detection stops these reads and leaves the original files intact. Other tools resume from saved task state.

To check approvals, the app verifies the signature of the Codex executable bundled with ChatGPT or Codex. It can run that executable with network access blocked and a temporary home containing only this app’s hook definitions. It compares their hashes with the approvals in your Codex settings. The temporary home receives no user settings, history or approvals. The app never grants or changes approvals. If it cannot confirm approval, check Hooks in Codex. Start a timer before closing the lid if detection remains uncertain.

The app records recovery status and time, overall and per-hook approval status and hashed task identifiers in `state.json`. The app does not copy session files. It keeps prompts, replies, command text and tool output out of its task state. Tracking expires after two hours without matching activity.

3.5.2 버전은 Mac에서 훅으로 작업을 감지합니다. 배포용 설치 파일은 macOS 26 이상을 사용하는 Apple Silicon MacBook을 지원합니다. 새 계정에서는 Codex 감지가 기본으로 꺼져 있습니다. 처음 연결할 때 Codex에서 이 앱의 명령을 검토하고 승인하세요. 일반 업데이트는 기존 명령을 유지합니다. 명령이나 승인 상태가 바뀌면 다시 확인하세요.

Codex의 ‘설정 → Hook → 사용자 구성’을 여세요. KEEP MOVING AND CODE ON에서 ‘모두 신뢰’를 권하고 목록에 이 앱의 훅 6개만 보이면 ‘모두 신뢰’를 누르세요. 그 외에는 각 항목을 펼쳐 `KEEP MOVING AND CODE ON.app` 안의 `codex_awake.py`를 실행하는 명령이 이 앱의 명령과 정확히 일치할 때만 승인하세요. ‘훅 1’은 해당 이벤트의 첫 번째 항목이라는 뜻입니다.

Codex를 연결하면 ‘설정 → 작업 자동 감지’나 ‘사용법 다시 보기’의 마지막 화면을 열 때, 또는 화면을 열어 둔 동안 `hooks.json`이나 `config.toml`이 바뀔 때 승인 상태를 갱신합니다. 이때 작업 기록을 읽거나 ‘모두 신뢰’ 안내 여부를 저장하지 않습니다. 작업 시작·종료 신호가 도착하는지는 짧은 작업으로 따로 확인하세요.

Codex 감지를 켜 두면 앱은 Codex를 연결할 때, 이 앱을 열 때(업데이트 후 재실행 포함), ‘연결 다시 확인’을 누를 때마다 `~/.codex/sessions/`에서 최근 2시간 안에 수정된 Codex 데스크톱과 CLI의 주 세션을 한 번 읽어 진행 중인 작업을 복구합니다. 기록을 주기적으로 읽지 않습니다. Mac이 잠자기에서 깨어나거나 메뉴를 열 때도 기록을 읽지 않습니다. 복구한 작업은 마지막 활동 시각을 유지합니다. 복구만으로는 훅의 시작·종료 신호를 확인한 것으로 표시하지 않습니다. Codex 감지를 끄면 기록을 읽지 않으며 원본 파일은 그대로 둡니다. 다른 도구는 앱에 저장된 작업 상태를 복원합니다.

앱은 승인 여부를 확인할 때 ChatGPT 또는 Codex에 포함된 Codex 실행 파일의 서명을 검증합니다. 서명 확인 후에는 네트워크 접근을 차단하고 이 앱의 훅 명령만 담은 임시 홈 폴더에서 해당 파일을 실행할 수 있습니다. 앱은 명령의 해시를 Codex 설정에 저장된 승인값과 대조합니다. 임시 폴더에 사용자 설정이나 기록, 승인값을 복사하지 않으며 승인을 대신하거나 변경하지 않습니다. 승인 여부가 불확실하면 Codex의 ‘설정 → Hook’에서 직접 확인하세요. 작업 감지를 확인하기 어렵다면 덮개를 닫기 전에 타이머를 설정하세요.

앱은 `state.json`에 복구 상태와 시각, 전체 및 훅별 승인 상태, 해시 처리한 작업 식별자를 저장합니다. 세션 파일을 복사하지 않으며 작업 상태에는 질문·답변·명령 본문·도구 출력을 저장하지 않습니다. 마지막 활동 신호를 받은 뒤 2시간이 지나면 해당 작업의 감지를 끝냅니다.

## Tool settings and permissions · 도구 설정과 권한

When you select Claude Code or Antigravity, the app registers its hooks automatically. It uses incoming events to verify detection and does not read those tools’ conversation histories. Reusing the same hooks preserves verification. Replacing missing hooks resets verification only for the affected tool and keeps active tasks and timers.

Before editing tool settings, the app creates a hidden `.bak` file beside the original. Backups can contain unrelated private settings and remain after removal. Review them locally. Keep settings, backups, session files, raw logs and QR links out of issue reports.

Claude Code나 Antigravity를 선택하면 앱이 해당 도구의 훅을 자동으로 등록합니다. 두 도구의 대화 기록은 읽지 않고 훅이 보낸 신호로 감지 여부를 확인합니다. 같은 훅을 다시 사용하면 이전 확인 결과를 유지합니다. 누락된 훅을 다시 등록하면 해당 도구만 다시 확인하며, 진행 중인 작업과 타이머는 유지합니다.

앱은 도구 설정 파일을 수정하기 전에 같은 폴더에 숨김 파일로 백업합니다. 확장자는 `.bak`입니다. 이 파일에는 다른 설정과 비밀 정보가 남을 수 있으며 연동을 해제한 다음에도 보관됩니다. 설정 파일, 백업, 세션 파일, 원본 로그와 QR 링크는 공개 이슈에 올리지 마세요.

The app checks connectivity with [Apple](https://captive.apple.com/hotspot-detect.html). Location access lets it read Wi-Fi names. Accessibility access is optional and permits the app to control the Mac through the Wi-Fi menu. Only enable it if needed. The Keep Awake helper handles short-lived requests from the active login session. It receives no prompt data.

앱은 [Apple의 연결 확인 페이지](https://captive.apple.com/hotspot-detect.html)에 접속해 인터넷 연결을 확인합니다. 위치 접근은 Wi-Fi 이름을 읽는 데 씁니다. 선택 사항인 손쉬운 사용 권한을 허용하면 앱이 Mac을 제어할 수 있습니다. Wi-Fi 메뉴 직접 제어가 필요할 때만 켜세요. 잠자기 방지 도우미는 현재 로그인한 사용자의 잠자기 방지 요청을 일정 시간만 유지하며 프롬프트는 받지 않습니다.
