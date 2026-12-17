# KEEP MOVING AND CODE ON

Develop the app and power service in this repository from version 3.0 (build 18) onward. Start changes from `main`. Keep the public checkout buildable without release credentials, custom artwork or signed shortcuts.

- `HotspotSwitch/` contains the menu bar app, Wi-Fi switching, task settings and virtual display support. Keep network decisions on the serial queue and display changes on the main thread.
- `LidGuard/` contains the power service and tool integrations. Restore only settings the service changed. Preserve user commands when updating integrations.
- `release/` contains build and packaging scripts. Keep signing keys, local configuration and test logs out of commits.

Follow [the contribution guide](CONTRIBUTING.md) for testing. Keep English and Korean text in sync. Use temporary settings and simulated services for automated tests. Report hardware checks separately. Local verification does not require installation, notarization or publication.
