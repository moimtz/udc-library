# UDC Library: installation and user guide

A PDF library organised with the UDC (Universal Decimal Classification), for a small group of people. This guide
goes from a fresh installation to everyday use.

- The project overview is in the root [README](../README.md).
- How it works inside: [design.md](design.md).
- To change the code: [development.md](development.md).
- To move an installation made before 1.0.0 (old folder layout): [upgrade-old-layout.md](upgrade-old-layout.md).

## 0. What gets installed

There are three pieces:

| Piece | Where | What for |
|---|---|---|
| **Server** | A Windows PC that is always on | Stores the PDFs and their records, and runs the searches |
| **AI service** (optional) | The same PC | The "Analyze" button: proposes the type, fields and UDC from the PDF |
| **App** | Each laptop (Windows) and phone (Android) | Search, open and add files |

The devices reach the server through **Tailscale**, a private network between your machines. The server is never
exposed to the internet.

You need:
- a Tailscale account;
- on the server PC, about 4 GB of free RAM for the AI, plus the disk space the library will take.

In this guide, `PC-NAME` is the server's name in Tailscale (for example `library-pc`).

---

## 1. Server

On the PC that will be the server, with your own Windows account.

### 1.1 Programs

1. **Tailscale** (tailscale.com/download):
   - Install it and sign in with your account.
   - In its icon's menu, turn on **"Run unattended"**, so it stays connected even when nobody is logged on to
     Windows.
   - In the web console (login.tailscale.com), turn on **MagicDNS** and note the PC's name.
2. **Python 3.11 or later** (python.org): when installing, tick *"Add python.exe to PATH"*.
3. **Git for Windows** (git-scm.com), with Git Bash.

### 1.2 Code

In **Git Bash**:
```bash
git clone --filter=blob:none --sparse https://github.com/moimtz/udc-library.git /c/udc-library
cd /c/udc-library
git sparse-checkout set server ai shared
```
`--sparse` and `sparse-checkout` download only what the server needs: `server`, `ai` and `shared`, without the app,
the tools or the documentation. To get everything: `git sparse-checkout disable`.

### 1.3 Install

Double-click `C:\udc-library\server\scripts\install_server.bat`. Do not run it from Git Bash, because there the
password cannot be typed hidden. The script:

1. creates the Python environment (`server\.venv`) and installs what it needs;
2. asks for the **username and password of the library's administrator**;
3. imports the full UDC tree (about a minute).

### 1.4 Settings (optional)

Open `server\scripts\run_server.bat` in Notepad:

| Setting | Default | What it is |
|---|---|---|
| `BUDC_HOST` | `tailscale` | Listen only on the PC's Tailscale IP, detected at start-up |
| `BUDC_PORT` | `8765` | Port; change it if it clashes with another program |
| `BUDC_MAX_STORAGE_GB` | `20` | Space limit for the files (plus the trash) |
| `BUDC_DATA_DIR` | `server\data` | Data folder; it can be on another drive |
| `BUDC_TRASH_DAYS` | `30` | Days deleted items are kept |

To change a setting, edit it and restart the server.

### 1.5 Check

1. Double-click `server\scripts\run_server.bat`. It must say `listening on http://100.x.y.z:8765`.
   - If Windows asks about the firewall, allow access on private networks.
   - If Tailscale is not connected yet, the server says so and retries every 10 seconds.
2. From another device on your Tailscale network, open `http://PC-NAME:8765/api/health` in a browser. It must
   answer `{"ok": true, ...}`.

The server listens only on the Tailscale IP: even on the same PC the address is `http://PC-NAME:8765`, not
`127.0.0.1`.

### 1.6 Start on boot (also after a power cut)

There are three pieces, and if one is missing the server does not come back by itself.

1. **The PC turns on when power returns.** In the BIOS/UEFI (usually F2 or Del at power-on), look for an option
   such as **AC Recovery**, **Restore on AC Power Loss** or **After Power Failure**, and set it to **Power On**. If
   the PC asks for a BIOS password or a BitLocker PIN at boot, it cannot start by itself.
2. **It does not go to sleep.** In a Command Prompt as administrator:
   ```
   powercfg /change standby-timeout-ac 0
   powercfg /change hibernate-timeout-ac 0
   ```
3. **Start-up tasks.** Close the `run_server.bat` window, then right-click
   `server\scripts\install_autostart.bat` > **Run as administrator**.
   - It asks for your Windows password. With a Microsoft account, it is the account password, not the PIN.
   - It creates two tasks that start with Windows, **without anyone logging on**:
     - `UDCLibrary`: the server, 30 s after boot;
     - `UDCLibrary-AI`: the AI, 1 minute after boot. It is skipped if the AI is not installed (section 2).
   - They run with no window. What they would show goes to `server\logs\server.log` and `ai\logs\ai.log`.
   - If they crash, they restart by themselves.

To check, restart the PC **without logging on** and try `/api/health` from another device.

Day-to-day handling, in a Command Prompt:

| What | Command |
|---|---|
| Are they running? | `schtasks /Query /TN UDCLibrary /V /FO LIST` (see "Status") |
| Stop | `schtasks /End /TN UDCLibrary` and `schtasks /End /TN UDCLibrary-AI` |
| Start without rebooting | `schtasks /Run /TN UDCLibrary` (same for `UDCLibrary-AI`) |
| Watch the log | `powershell Get-Content "C:\udc-library\server\logs\server.log" -Wait -Tail 30` |
| Remove the tasks | `install_autostart.bat /remove` (as administrator) |

Three things to keep in mind:
- With the tasks installed, **do not open `run_server.bat`**: the port is already taken. To watch the server in a
  window, stop the task first.
- If you change your Windows password, run `install_autostart.bat` again.
- In Git Bash, `schtasks` options take a double slash: `schtasks //End //TN UDCLibrary`.

### 1.7 Access for your friends

Every device must be on your Tailscale network. For other people there are two options, both in the Tailscale
console:
- share the PC with them (**"Share node"**): they see only that machine;
- add them to your network.

**Do not use `tailscale funnel`**: it would expose the server to the internet.

If you prefer HTTPS:
1. Set `BUDC_HOST=127.0.0.1` in `run_server.bat`.
2. Publish the port with `tailscale serve`; see `tailscale serve --help`, as its syntax changes between versions.
3. HTTPS must be turned on in the Tailscale console.

---

## 2. AI service (optional)

The app's **"Analyze"** button proposes the type, the fields and three UDC numbers by reading the PDF itself. A
separate service on the same PC does this, listening only on `127.0.0.1:8766`. Without it the library works the
same; the app just disables the button.

### 2.1 Install

In a Command Prompt:
```
cd C:\udc-library\ai
python -m venv .venv
.venv\Scripts\python.exe -m pip install torch --index-url https://download.pytorch.org/whl/cpu
.venv\Scripts\python.exe -m pip install -r requirements.txt
```
Scanned PDFs need the Tesseract OCR. While installing it, tick the languages you need:
```
winget install UB-Mannheim.TesseractOCR
```
Then build the tree index:
```
.venv\Scripts\python.exe -m udc_ai index
```
The first time, it downloads the `bge-m3` model (~2.3 GB) and computes the index of ~72,000 classes. On an ordinary
CPU this **takes hours**, but it is done only once. If it is too slow, set `EMBEDDING_MODEL` to
`intfloat/multilingual-e5-small` in `ai\config.py`, which is lighter.

### 2.2 Start

- **By hand:** `ai\scripts\run_ai.bat`. It must say `AI service ready: udc_classify.`
- **With the PC:** the `UDCLibrary-AI` task from 1.6. If you installed the AI after those tasks, run
  `install_autostart.bat` again.

On the server PC itself, `http://127.0.0.1:8766/health` must say `"ready": true`.

Memory use:
- The models are loaded with the first analysis, which takes about a minute longer.
- They take ~2.5 GB while in use and are freed after 15 minutes without work. Change this with
  `SERVICE_IDLE_MINUTES` in `ai\config.py`.

### 2.3 CPU or GPU

Choose with `set UDC_AI_DEVICE=...` in `ai\scripts\run_ai.local.bat`, a file you create (not in git, so `git pull`
never clashes with it; `run_ai.bat` calls it and its settings block lists every variable):
- `cpu` (default): never uses the graphics card.
- `auto`: uses the GPU only while nobody else does, with a memory cap. It is meant for a shared PC whose owner has
  priority.
- `gpu`: uses the GPU whenever there is one.

`auto` and `gpu` need PyTorch with CUDA. The same file takes the limits of `auto` (`UDC_AI_GPU_...`), to tune with what
`nvidia-smi` shows on that PC. Details in `ai\README.md`, "CPU or GPU".

---

## 3. App

### 3.1 Install

Download the latest version from the repository's **Releases** page on GitHub:

- **Android**: `UDCLibrary-<version>-android.apk`.
  - Open it on the phone and install it. Android will ask to allow "install unknown apps" from the browser or the
    file manager.
  - The first time you upload files, it asks for permission to show notifications. Accept it to follow the
    progress with the phone locked.
  - Updates install over the previous version.
- **Windows**: `UDCLibrary-<version>-windows.zip`.
  - Unzip it anywhere and open `udc_library.exe`. No installation is needed.
  - If Windows shows "Windows protected your PC", choose "More info" > "Run anyway". It appears because the app is
    not signed for Windows.

Also install **Tailscale** on every device, on the same network as the server, and keep it connected.

### 3.2 First start

1. Open the app. In **Server address** type `http://PC-NAME:8765`, and log in with the administrator from 1.3.
2. **Users** (side menu): create an account for each person. There are three roles:
   - `viewer`: searches and opens;
   - `editor`: also adds, edits and deletes;
   - `admin`: also manages the users.
3. **Settings**: language (also used for the names of the UDC classes), colour palette and cache size.

The app is in English or Spanish; this guide uses the English names of its buttons and menus.

### 3.3 Building the app (developers only)

You need the Flutter SDK, Visual Studio 2022 with "Desktop development with C++", and Android Studio. The steps
and the APK signing are in `client\README.md`.

---

## 4. Using the library

- **Search panel** (top left; on a phone, the start screen):
  - **UDC number**:
    - `61` finds 61 and its subdivisions, also inside combinations (`616.1`, `004.8:61`, `61(460)`).
    - `004.8:61` asks for both parts; `(460)` finds everything about Spain.
    - "Exact search" looks for the number as written, with `*` and `?` as wildcards.
    - "Include cancelled" adds items classified with cancelled numbers whose replacement falls under the one
      searched.
    - A badly written number is marked in red, with the error below it.
  - **Text**:
    - words in any order, `"exact phrase"`, `physics | chemistry` (or `OR`), `AND`, `networks -social`;
    - wildcards such as `electr*`;
    - an ISBN is found with or without hyphens.

    **Field** limits the search to the ticked fields; with none ticked, it searches them all.
  - The 🌳 button opens the **Number builder**: the tree with sign buttons (`+ / : :: [ ]`) to build a number by
    clicking.
  - "Search" with everything empty lists the whole library.
  - The fold button in the header folds the search panel; tap its title to open it again.
- **UDC tree** (below the search panel):
  - The [+]/[−] boxes expand and collapse; clicking a class does not open it (only collections of subdivisions such
    as `52-1/-8` open with a click).
  - Clicking a class puts it in the "UDC number" box, as in the Number builder: it replaces the class at the cursor;
    type a sign (`:`, `+`, `/`) first to add another one. With the search panel folded, the click searches at once.
  - The ⓘ icon opens the information window: notes, "Including", combination examples (`◇`) and "See also".
    "More info" lists the cancelled classes that are classified there today.
- **Results** (on the right; on a phone they slide in from the right):
  - Click a title to open the record: cover, highlighted matches and the **UDC breakdown** (each part with its
    meaning).
  - With `OR` in the Text box, chips above the results give each alternative and its count; a chip shows only its
    results.
  - They can be sorted by title, author, year or date added.
  - The check boxes select several items to keep offline or move to the trash.
  - Automatic values nobody has confirmed carry ✦; its tooltip gives the source and the confidence.
- **Adding files**: side menu > "Add files".
  - All the chosen files start uploading at once. Each one gets its own window ("2 of 5") with its progress bar and
    the time left.
  - In each window, choose the cover page and the item type. The fields are Zotero's for that type.
  - Fill in the values by hand, with "Fill automatically" (DOI, ISBN, arXiv) or with **"Analyze"**. What you
    already typed is never overwritten: the AI's proposals appear as suggestions.
  - If the file looks like a duplicate, choose "Replace existing", "Keep both" or "Skip file".
- **When saving**, the app warns in two cases. They are only warnings: you can save anyway.
  - if the UDC uses a cancelled class; it then offers its replacements;
  - if the item type and the form auxiliary do not match, for example a thesis without `(043)`.
- **Supplementary material and notes**: in the record. Each file has its label (Errata, Solutions manual…).
- **Trash**: deleted items disappear at once and can be restored. The server keeps them for 30 days.
- **Offline**: the app starts even when the server does not answer.
  - It shows the tree and the files saved on the device, with a simple filter.
  - It reconnects by itself when the server is back.

---

## 5. Maintenance

### Updating

1. Stop the server and the AI: `schtasks //End //TN UDCLibrary` and `schtasks //End //TN UDCLibrary-AI`.
2. In Git Bash:
   ```bash
   cd /c/udc-library
   git pull
   server/.venv/Scripts/python.exe -m pip install -r server/requirements.txt
   ai/.venv/Scripts/python.exe -m pip install -r ai/requirements.txt
   ```
3. Start them again: `schtasks //Run //TN UDCLibrary` and `schtasks //Run //TN UDCLibrary-AI`.

`git pull` never touches the data. The release notes of each version (`docs/changes/`) say whether anything else is
needed.

### Re-importing the UDC tree

Needed when `shared/data/udc/udcs-skos.rdf` changes, for example after a new download or a new language. With the
server stopped, in a Command Prompt:
```
cd C:\udc-library\server
.venv\Scripts\python.exe -m library_server import-udc
```
- It takes every language in the RDF and needs about 20 seconds.
- It replaces only the tree and links the books to their classes again. Books, users and files are not touched.
- When the app reconnects, it downloads the new tree.

### Users and the administrator's password

Users are managed in the app: menu > "Users".

If you forget the administrator's password, create the account again with the same username:
```
cd C:\udc-library\server
.venv\Scripts\python.exe -m library_server create-admin
```

### Backup

Copy the whole `server\data` folder to another drive or machine regularly. It holds the database, the PDFs, the
covers and the trash. If you use the AI, also copy `ai\data\feedback.db`, which holds what it learned.

The server makes a daily copy of the database in `server\data\backups\`, but it is on the same drive, so it does
not replace an external copy.

### Moving the server to another PC

1. Install the new PC as in sections 1 and 2, with the same version of the code.
2. Stop the server and the AI on both machines.
3. Copy the whole `server\data` from the old PC over the new one's. Users and passwords are inside the database.
4. If you use the AI, also copy `ai\data\feedback.db`, `ai\data\reranker.pkl` and the `ai\data\service_cache`
   folder.
5. On the old PC, remove the start-up tasks: `install_autostart.bat /remove`.
6. In the app, change the server address and log in again.

### Bulk import

To load many PDFs without uploading them over the network: copy them to the server PC and import them from a local
folder. There are three steps, and you review the plan before loading.

1. **Analyze** with the AI. It is slow but can be resumed; the result is a `results.json`:
   ```
   cd C:\udc-library\ai
   .venv\Scripts\python.exe -m udc_ai run C:\Import --ocr --resume --out C:\Import\results.json
   ```
   If the AI service is running, stop it first, so the model is not loaded twice. Run it on the server PC: it also
   leaves there what the AI needs to learn from each PDF later (see step 4).
2. **Plan**. This step writes nothing to the database:
   ```
   cd C:\udc-library\server
   .venv\Scripts\python.exe -m library_server bulk-import plan C:\Import\results.json C:\Import
   ```
   - It creates `C:\Import\import_plan.xlsx`, with one row per PDF. In Excel you can change the white columns:
     action (`load` / `skip`), type, title, authors, date, UDC and cover page.
   - Duplicates and unreadable PDFs are set to `skip`.
   - With `--gold file.csv` (columns `file,udc,nota`) you can give your own notations.
3. **Load**, with Excel closed:
   ```
   .venv\Scripts\python.exe -m library_server bulk-import load C:\Import\import_plan.xlsx --user <your username>
   ```
   - It copies each PDF into the library; the originals are not touched.
   - The items get the tag `import YYYY-MM-DD` and, when something was doubtful, `to review`.
   - It writes `import_report_<date>.csv` with what it loaded, what it skipped and why.
   - It can be run again: a file already in the library is never added twice.
4. **Confirm in the app.** The imported UDC numbers are suggestions, not confirmed (the app marks them). Search by
   the tag `import YYYY-MM-DD` (or `to review`), open each item, check or correct its UDC and save: from then on it
   is confirmed, and the AI learns from it. The import alone teaches the AI nothing.

---

## 6. Common problems

- **"Cannot reach the server"**: check three things:
  - that the server is running (`/api/health`);
  - that Tailscale is connected on both devices;
  - that the app's address matches the PC's name and port.
- **With the start-up tasks there is no window**: the messages are in `server\logs\server.log` and `ai\logs\ai.log`.
  - If there is no log, the task did not start: check its "Last Result" with
    `schtasks /Query /TN UDCLibrary /V /FO LIST`.
  - The most common cause is a changed Windows password.
- **"Tailscale is not connected yet"** in the log: Tailscale is not signed in or not connected. Open it from its icon;
  the server retries by itself.
- **The "Analyze" button is disabled**: the AI service is not running. Check `http://127.0.0.1:8766/health` on the
  server.
- **The tree shows only English names**: it was imported from an old RDF. Import it again (section 5).
- **A PDF does not open on Android**: there is no PDF viewer. Install one, for example Google Drive.
- **"Storage limit reached"**: raise `BUDC_MAX_STORAGE_GB` in `run_server.bat` and restart, or empty the trash.
- **Android will not install a new version**: it was signed with a different key. Uninstall the app and install it
  again.
