# Contributing · 기여 방법

Development takes place here from version 3.0 (build 18) onward. Start a branch from `main` in your fork or this repository. Open a pull request against `main` for review. For security issues, use [private reporting](SECURITY.md).

3.0(빌드 18)부터 이 저장소에서 앱과 전원 서비스를 개발합니다. 이 저장소나 자신의 포크에서 `main`을 기준으로 브랜치를 만들고, 수정한 내용을 이 저장소의 `main`에 Pull Request(병합 요청)로 보내 주세요. 보안 문제는 [비공개로 신고](SECURITY.md)해 주세요.

## Build and test · 빌드와 테스트

Use an Apple silicon Mac with Xcode. Run these checks from the project root. They build and test locally using temporary settings and a simulated service lifecycle. Keep real hook files and system sleep settings out of automated tests.

Apple Silicon Mac에 Xcode를 설치한 뒤 프로젝트 폴더에서 실행합니다. 테스트는 임시 설정과 모의 전원 서비스를 사용합니다. 자동 테스트에서 실제 도구 설정이나 시스템 잠자기 설정을 바꾸지 마세요.

```sh
/bin/zsh HotspotSwitch/build.sh --test
/bin/zsh HotspotSwitch/build.sh --portable
```

The portable build downloads pinned dependencies on first use. Include a regression test and describe the behavior before and after your change. List which checks you ran, which actions you tested on hardware and which remain unverified. Update the Korean and English UI and instructions together.

처음 `--portable`로 빌드할 때 지정된 버전의 외부 파일을 내려받습니다. 변경 전후의 동작을 설명하고 문제가 다시 생기는지 확인할 테스트를 추가하세요. 자동 검사 결과와 실제 기기에서 확인한 내용, 아직 확인하지 않은 항목을 각각 적어 주세요. 한국어와 영어 화면 문구와 설명을 함께 수정합니다.

| Change · 변경 대상 | Include · 확인할 동작 |
| --- | --- |
| Task hooks · 작업 연동 | Matching progress, missing stops, overlapping tasks, custom hooks, rollback · 같은 작업의 진행 신호, 종료 누락, 동시 작업, 사용자 명령 보존, 실패 복구 |
| Wi-Fi | Wi-Fi loss with and without power, work-only mode, radio off, retries, manual selection, no switch on charger or lid changes · 충전 중과 배터리 사용 중 Wi-Fi 연결 해제, 작업 중에만 자동 연결, Wi-Fi 끄기, 재시도, 수동 선택, 전원·덮개 변화만으로는 전환하지 않는지 확인 |
| Power service · 전원 서비스 | User switch, lid reopening, expiry and restoration, unplug timer (10/20/30 minutes), reconnecting power, task and manual timer takeover · 사용자 전환, 덮개 다시 열기, 요청 만료와 설정 복구, 전원 분리 후 타이머(10분·20분·30분), 재연결, 작업·수동 타이머로 전환 |
| Installer · 설치 프로그램 | Fresh install, signed upgrade, reinstall, downgrade rejection and recovery · 신규 설치, 서명된 앱 업데이트, 재설치, 이전 빌드 거부와 복구 |
| Sparkle | Signed feed and package, interruption, tasks during download, relaunch · 목록과 패키지 서명, 다운로드 중단, 도중에 시작한 작업, 재실행 |
