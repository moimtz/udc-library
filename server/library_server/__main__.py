"""Command line of the library server.  Run from the server folder (scripts\*.bat do it for you):

    python -m library_server                      start the server (the same as `serve`)
    python -m library_server serve
    python -m library_server create-admin         create or reset an administrator account
    python -m library_server import-udc [rdf]     load the UDC tree (default: shared/data/udc/udcs-skos.rdf)
    python -m library_server bulk-import ...      bulk import of local PDFs (see library/bulk_import.py)
"""
import sys

COMMANDS = ("serve", "create-admin", "import-udc", "bulk-import")


def main() -> None:
    cmd = sys.argv[1] if len(sys.argv) > 1 else "serve"
    if cmd not in COMMANDS:
        print(__doc__)
        sys.exit(f"Unknown command: {cmd}")
    sys.argv = [f"library_server {cmd}"] + sys.argv[2:]   # each command reads its own arguments
    if cmd == "serve":
        from library_server.app import serve
        serve()
    elif cmd == "create-admin":
        from library_server.create_admin import main as run
        run()
    elif cmd == "import-udc":
        from library_server.udc.importer import main as run
        run()
    else:
        from library_server.library.bulk_import import main as run
        run()


if __name__ == "__main__":
    main()
