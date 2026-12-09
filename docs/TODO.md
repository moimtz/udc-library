# To do

## GPU on the shared server PC: check that `auto` yields

`auto` already runs on the server PC (an RTX 3060 with 12 GB, shared with its owner's LLM agent, Qwen, which has
priority). One check is left, with the agent working:

- Start an analysis while the agent holds the GPU. It must run on the CPU, and `GET http://127.0.0.1:8766/health`
  must say in `device` that `another program holds N GB of the GPU`.
- If it does not, tune `UDC_AI_GPU_OTHERS_MAX_GB` (and, if needed, `UDC_AI_GPU_BUSY_UTILIZATION`) in
  `ai/scripts/run_ai.local.bat` with what `nvidia-smi` shows: the limit must sit between what the desktop uses alone
  and what it uses with the agent loaded.

## Server PC: move to 1.0.0

- Follow `docs/upgrade-old-layout.md` (new clone + `migrate_old_layout.ps1 -From <old folder>`).
- Re-import the tree afterwards: if it was imported before 27-11-2026 it only has the English names.

## App

- Optional: "Export selection (CSV)" in the selection bar.
- Review the interface on real screens: colours and sizes are only checked by the tests.
- `flutter analyze` warns that `flutter_lints` is missing from `pubspec.yaml` (it only affects the analysis).

## AI

- Calibrate the thresholds (`MIN_SIM`, `AUX_MIN_SIM`, `SOFTMAX_TEMP`) with the reference table.
- Load the v0.1.0 predictions into the reference table and compare versions with `evaluate`.
