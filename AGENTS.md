# KEEP MOVING AND CODE ON

Develop the app and power service in this repository from version 3.0 (build 18) onward. Start changes from `main`. Keep the public checkout buildable without release credentials, custom artwork or signed shortcuts.

- `HotspotSwitch/` contains the menu bar app, Wi-Fi switching, task settings and virtual display support. Keep network decisions on the serial queue and display changes on the main thread.
- `LidGuard/` contains the power service and tool integrations. Restore only settings the service changed. Preserve user commands when updating integrations.
- `release/` contains build and packaging scripts. Keep signing keys, local configuration and test logs out of commits.

Follow [the contribution guide](CONTRIBUTING.md) for testing. Keep English and Korean text in sync. Use temporary settings and simulated services for automated tests. Report hardware checks separately. Local verification does not require installation, notarization or publication.

## 제품 기준선과 커밋·푸시

[현재 버전의 제품 기준선](docs/APP_SPEC.md)에서 덮개를 닫고 이동할 때 작업을 유지하는 과정과 iPhone 핫스팟 전환을 먼저 읽는다.

1. 제품 컨셉, 사용자 흐름, 기능, 입력·출력, 저장·동기화, 기본값, 예외 처리 또는 지원 범위가 바뀌면 커밋 전에 이 명세를 먼저 갱신한다. 구현된 동작과 계획을 구분하고 재현 예시와 완료 조건도 함께 고친다.
2. 작업 감지·수동 타이머·배터리 보호, iPhone의 핫스팟 활성화와 Mac의 연결·복귀를 각각 대조한다. 코드·테스트와 명세가 일치하는지 확인하고, 확인하지 못한 범위를 기록한다.
3. 변경된 기준이 명세에 빠져 있으면 커밋·푸시를 멈춘다. 관련 구현과 명세를 같은 커밋에 포함한다. 푸시 전에는 보낼 커밋에 두 변경이 모두 들어 있는지 확인하고 함께 푸시한다. 사용자가 푸시를 보류한 경우에는 로컬 커밋까지만 진행한다.

Read the [current product specification](docs/APP_SPEC.md) before planning a change. If behavior, defaults, data or recovery rules change, update the specification and examples before committing. Verify both sides of the Mac and iPhone handoff. Commit implementation and specification together. Before pushing, check that the outgoing commit contains both. Honor any request to keep the commit local.
