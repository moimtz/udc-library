# To do

## GPU on the shared server PC (before switching `DEVICE_MODE` to `auto`)

The AI service already has the `cpu` (current), `auto` and `gpu` modes (see `ai/README.md`, "CPU or GPU"). The
server PC is shared: its owner runs an LLM agent (Qwen) on the GPU, an RTX 3060 with 12 GB, which has
priority. Before turning on `auto` there:

1. **Run `nvidia-smi` twice** on that PC: once with the owner's agent idle, once with it working. Note the memory
   used, the processes and the "CUDA Version".
2. **Learn how the agent uses the card**:
   - Is its model always loaded, or only while someone uses it?
   - How much GPU memory does it take when idle, and when working?
3. **Write them in `ai/scripts/run_ai.local.bat`** (not in git; empty = the value in `ai/config.py`):
   - `UDC_AI_GPU_OTHERS_MAX_GB`: currently 1.0, a provisional value. It must sit between what the desktop uses
     alone and what it uses with the agent loaded;
   - `UDC_AI_GPU_MAX_MEMORY_GB`;
   - `UDC_AI_GPU_MIN_FREE_GB`;
   - `UDC_AI_GPU_BUSY_UTILIZATION`.

   If the agent keeps its model loaded all the time, in `auto` the AI will almost never use the GPU. That is the
   right behaviour when the owner has priority.
4. **Install in the `ai` virtual environment**:
   - torch with CUDA, matching the driver's CUDA version;
   - `nvidia-ml-py`.

   Then try `set UDC_AI_DEVICE=auto` in `run_ai.local.bat`. `GET http://127.0.0.1:8766/health` reports in `device`
   where the work runs and why.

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
