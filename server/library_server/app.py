"""The FastAPI application: routers, start-up (database, maintenance) and health check.

Start the server with  python -m library_server  (see __main__.py), normally through scripts/run_server.bat."""
import asyncio
from contextlib import asynccontextmanager

import uvicorn
from fastapi import FastAPI

from library_server import config
from library_server import maintenance
from library_server.db import init_db
from library_server.api import ROUTERS

VERSION = "1.0.0"


@asynccontextmanager
async def lifespan(app: FastAPI):
    init_db()
    await asyncio.to_thread(maintenance.run_all)
    task = asyncio.create_task(maintenance.loop())
    yield
    task.cancel()


app = FastAPI(title="UDC Library", version=VERSION, lifespan=lifespan)
for router in ROUTERS:
    app.include_router(router)


@app.get("/api/health")
def health():
    return {"ok": True, "name": "UDC Library", "version": VERSION}


@app.get("/")
def root():
    return {"name": "UDC Library server", "status": "running"}


def serve() -> None:
    host = config.listen_host()
    print(f"UDC Library listening on http://{host}:{config.PORT}")
    uvicorn.run(app, host=host, port=config.PORT)
