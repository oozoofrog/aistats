#!/usr/bin/env python3
"""Broadcast public Cydeck versions. Only a local signal can request a refresh."""
import asyncio
import json
import logging
import re
import signal
import time
import urllib.request

FEED = "https://api.github.com/repos/oozoofrog/cydeck/releases/latest"
PORT = 48562
MAX_CLIENTS = 512
VERSION = re.compile(r"v(?:0|[1-9][0-9]{0,3})(?:\.(?:0|[1-9][0-9]{0,3})){2}")


def manifest_from_feed(data):
    tag = data.get("tag_name")
    if data.get("draft") is not False or data.get("prerelease") is not False:
        return None
    if not isinstance(tag, str) or not VERSION.fullmatch(tag):
        return None
    version = tag[1:]
    name = f"Cydeck-{version}-universal.dmg"
    url = f"https://github.com/oozoofrog/cydeck/releases/download/{tag}/{name}"
    for asset in data.get("assets", []):
        if (asset.get("name") == name and asset.get("browser_download_url") == url
                and re.fullmatch(r"sha256:[0-9a-f]{64}", asset.get("digest") or "")
                and 0 < asset.get("size", 0) <= 256_000_000):
            return {"tag_name": tag, "draft": False, "prerelease": False, "assets": [{
                key: asset[key] for key in ("name", "browser_download_url", "size", "digest")
            }]}
    return None


def latest():
    request = urllib.request.Request(FEED, headers={
        "Accept": "application/vnd.github+json",
        "User-Agent": "Cydeck-Release-Server",
        "Cache-Control": "no-cache",
    })
    with urllib.request.urlopen(request, timeout=15) as response:
        if response.geturl() != FEED or response.status != 200:
            return None
        return manifest_from_feed(json.loads(response.read(1024 * 1024)))


class Releases:
    def __init__(self):
        self.version = None
        self.manifest = None
        self.fetched = 0
        self.changed = asyncio.Event()
        self.refresh = asyncio.Event()
        self.connections = 0

    def publish(self, manifest):
        if manifest is None:
            return
        self.fetched = time.monotonic()
        self.manifest = json.dumps(manifest, separators=(",", ":")).encode("ascii")
        version = manifest["tag_name"][1:]
        if version != self.version:
            self.version = version
            self.changed.set()
            self.changed = asyncio.Event()
            logging.info("Serving Cydeck %s", version)

    async def monitor(self):
        while True:
            self.refresh.clear()
            try:
                self.publish(await asyncio.to_thread(latest))
            except Exception as error:
                logging.warning("Release lookup failed (%s)", type(error).__name__)
            try:
                # Publishing on the Mac signals this job immediately. This
                # backstop also covers releases published from another machine.
                await asyncio.wait_for(self.refresh.wait(), 900)
            except asyncio.TimeoutError:
                pass

    async def client(self, reader, writer):
        self.connections += 1
        disconnected = None
        try:
            if self.connections > MAX_CLIENTS:
                writer.write(b"HTTP/1.1 503 Busy\r\nConnection: close\r\n\r\n")
                return
            headers = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 5)
            if headers.split(b"\r\n", 1)[0] != b"GET /v1/releases HTTP/1.1":
                writer.write(b"HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n")
                return
            if b"accept: application/json" in headers.lower().split(b"\r\n"):
                # Never fetch upstream on a client request. Fail closed on stale data.
                if self.manifest is None or time.monotonic() - self.fetched > 1800:
                    writer.write(b"HTTP/1.1 503 Stale\r\nConnection: close\r\n\r\n")
                    return
                writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                             b"Cache-Control: no-store\r\nVary: Accept\r\nConnection: close\r\n\r\n"
                             + self.manifest)
                await asyncio.wait_for(writer.drain(), 5)
                return
            writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
                         b"Cache-Control: no-store, no-transform\r\n"
                         b"X-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n")
            disconnected = asyncio.create_task(reader.read(1))
            last = None
            while not disconnected.done():
                changed = self.changed
                if last != self.version and time.monotonic() - self.fetched <= 1800:
                    last = self.version
                    writer.write(f"data: {last}\n\n".encode("ascii"))
                else:
                    writer.write(b": keepalive\n\n")
                await asyncio.wait_for(writer.drain(), 5)
                update = asyncio.create_task(changed.wait())
                try:
                    await asyncio.wait([update, disconnected], timeout=55,
                                       return_when=asyncio.FIRST_COMPLETED)
                finally:
                    update.cancel()
        except (asyncio.TimeoutError, asyncio.IncompleteReadError, asyncio.LimitOverrunError, OSError):
            pass
        finally:
            if disconnected is not None:
                disconnected.cancel()
                await asyncio.gather(disconnected, return_exceptions=True)
            writer.close()
            self.connections -= 1


async def main():
    releases = Releases()
    asyncio.get_running_loop().add_signal_handler(signal.SIGUSR1, releases.refresh.set)
    server = await asyncio.start_server(releases.client, "127.0.0.1", PORT, limit=8192)
    async with server:
        await releases.monitor()


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")
    asyncio.run(main())
