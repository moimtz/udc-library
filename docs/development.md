# Development

For whoever changes the code. The project layout is in the root `README.md`, and each part has its own README:

- [client](../client/README.md): the app; building and releases;
- [server](../server/README.md): the server;
- [ai](../ai/README.md): the AI service;
- [shared](../shared/README.md): what the parts share.

## Where each change goes

- **App**: the code lives in `client/app/`. `client/setup.ps1` builds `client/build/` (not in git), where the app is
  compiled and tested. Run `setup.ps1` again after every change.
- **Contracts between parts**: they live in `shared/contracts/`.
  - If you change a server route or an AI action, update `api.md` or `ai_tasks.md`.
  - If you change a UDC syntax rule, change it both in `shared/python/udc_core/syntax.py` and in
    `client/app/lib/core/udc_syntax.dart`, and add its cases to `udc_syntax_cases.json`.
- **App texts**: they are written in English in the code, with `tr('...')`, and their translation goes in
  `client/app/lib/core/l10n_es.dart`.

## Tests

All of them must pass before a release.

| Part | How | Count (1.2.0) |
|---|---|---|
| Server | in `server`: `.venv\Scripts\python.exe -m pytest tests -q` (needs `pip install pytest`) | 48 |
| AI | in `ai`: `.venv\Scripts\python.exe -m unittest discover -s tests -t .` | 89 |
| Shared (`udc_core`) | at the root: `server\.venv\Scripts\python.exe -m unittest discover -s shared/python/tests -t shared/python/tests` | 14 |
| App | in `client\build` (after `setup.ps1`): `flutter test` and `flutter analyze` | 100 |

Notes about the tests:
- The app tests draw each screen at laptop and phone sizes, in English and in Spanish, with no server. Any overflow
  (the red stripes) makes them fail.
- The UDC syntax cases are in `shared/contracts/udc_syntax_cases.json`, and both the Python and the Dart tests use
  them.
- The AI's device modes (`cpu`, `auto`, `gpu`) are tested with a simulated graphics card.

## Testing without leaving anything running

1. Start the server and the AI in their own windows: `server\scripts\run_server.bat` and `ai\scripts\run_ai.bat`.
   To use them only on the same machine, first run `set BUDC_HOST=127.0.0.1` in that window.
2. When done, stop them with **Ctrl+C**.
3. Check with `tasklist | findstr /i python` that nothing is left running.

Do not install the start-up tasks (`install_autostart.bat`) on a machine used only for testing.

## Release

`client\release.ps1` runs the app tests and leaves the Windows `.zip` and the APK in `client\release\<version>\`.
- It asks for the signing key's password; see `client/README.md`, "Release".
- The version must be the same in `client/app/pubspec.yaml`, `kAppVersion` (`client/app/lib/core/theme.dart`) and
  `VERSION` (`server/library_server/app.py`).
- The changes of each version are described in `docs/changes/<version>.md`.
- To publish on GitHub:
  ```bash
  gh release create v<version> client/release/<version>/* --title "UDC Library <version>" --notes-file docs/changes/<version>.md
  ```
