# Moving an installation from the old layout to 1.0.0

Only for a server installed before 1.0.0, with the folders `biblioteca_udc` (server) and `udc_poc` (AI). A new
installation needs none of this: follow [guide.md](guide.md).

In 1.0.0 the code lives in `server`, `ai` and `shared`, and this repository starts a new history. So the old clone
cannot simply `git pull`. Instead:
1. you keep the old folder aside and clone the new repository;
2. a script moves what git does not keep (database, PDFs, virtual environments, index, logs) from the old folder.

1. **Stop everything** (Command Prompt):
   ```
   schtasks /End /TN BibliotecaUDC
   schtasks /End /TN BibliotecaUDC-Clasificador
   ```
2. **Rename the old folder** (e.g. `C:\udc-library` → `C:\udc-library-old`) and **clone the new repository** (Git
   Bash):
   ```bash
   git clone --filter=blob:none --sparse https://github.com/moimtz/udc-library.git /c/udc-library
   cd /c/udc-library
   git sparse-checkout set server ai shared
   ```
3. **Run the move script** (PowerShell **as administrator**):
   ```
   cd C:\udc-library
   powershell -ExecutionPolicy Bypass -File server\scripts\migrate_old_layout.ps1 -From C:\udc-library-old
   ```
   The script does three things:
   - it moves the data to its new place, including what the AI learned on that PC (`feedback.db`);
   - it creates the start-up tasks with their new names, `UDCLibrary` and `UDCLibrary-AI`, and removes the old ones (it asks for the Windows
     password);
   - at the end, it says what is left in the old folder.

   It can be run again safely: what is already in place is not touched, and it deletes nothing.
4. **Import the tree again** if it was imported before 27-11-2026, because then it only has the English names
   (Command Prompt):
   ```
   cd C:\udc-library\server
   .venv\Scripts\python.exe -m library_server import-udc
   ```
5. **Start** with `schtasks /Run /TN UDCLibrary` and `schtasks /Run /TN UDCLibrary-AI`, or restart the PC.
   From another device, `http://PC-NAME:8765/api/health` must say `"version": "1.0.0"` or later.
6. **On the phones**, uninstall the old app and install 1.0.0 or later. It is signed with a different key, and Android will
   not install it over the old one.
7. **When everything works**, delete the old folder. The script says whether anything is left in it.
