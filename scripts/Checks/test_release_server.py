import asyncio
import importlib.util
import unittest
from pathlib import Path


def load(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).resolve().parents[1] / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


server = load("release-server")


class ServerTests(unittest.IsolatedAsyncioTestCase):
    def test_only_public_official_images(self):
        import tempfile
        with tempfile.TemporaryDirectory() as root:
            image = Path(root) / "Cydeck-1.11.0-universal.dmg"
            image.write_bytes(b"image")
            release = load("release-manifest").manifest(image)
        self.assertEqual(server.manifest_from_feed(dict(release, body="excluded")), release)
        for field in ("draft", "prerelease"):
            self.assertIsNone(server.manifest_from_feed(dict(release, **{field: True})))
        for field, invalid in (("size", 0), ("digest", "bad"), ("browser_download_url", "https://other.example/")):
            asset = dict(release["assets"][0], **{field: invalid})
            self.assertIsNone(server.manifest_from_feed(dict(release, assets=[asset])))

    async def asyncSetUp(self):
        self.releases = server.Releases()
        self.local = await asyncio.start_server(self.releases.client, "127.0.0.1", 0)
        self.port = self.local.sockets[0].getsockname()[1]
        self.writers = []

    async def asyncTearDown(self):
        for writer in self.writers:
            writer.close()
            await writer.wait_closed()
        self.local.close()
        await self.local.wait_closed()

    async def connect(self, request=b"GET /v1/releases", accept=b"text/event-stream"):
        r, w = await asyncio.open_connection("127.0.0.1", self.port)
        self.writers.append(w)
        w.write(request + b" HTTP/1.1\r\nHost: localhost\r\nAccept: " + accept + b"\r\n\r\n")
        return r, await asyncio.wait_for(r.readuntil(b"\r\n\r\n"), 1)

    async def test_fanout_deduplication_and_reconnect(self):
        self.releases.publish({"tag_name": "v1.11.0"})
        readers = []
        for _ in range(25):
            reader, headers = await self.connect()
            self.assertIn(b"text/event-stream", headers)
            self.assertEqual(await asyncio.wait_for(reader.readuntil(b"\n\n"), 1), b"data: 1.11.0\n\n")
            readers.append(reader)
        self.releases.publish({"tag_name": "v1.11.0"})
        self.releases.publish({"tag_name": "v1.12.0"})
        reader, _ = await self.connect()
        for client in [reader] + readers:
            self.assertEqual(await asyncio.wait_for(client.readuntil(b"\n\n"), 1), b"data: 1.12.0\n\n")

    async def test_no_publication_or_admin_route(self):
        for request in (b"GET /", b"GET /v1/releases?x=1", b"POST /v1/releases", b"GET /admin"):
            _, headers = await self.connect(request)
            self.assertIn(b"404", headers)

    async def test_metadata_fallback_expires(self):
        self.releases.publish({"tag_name": "v1.12.0"})
        client, headers = await self.connect(accept=b"application/json")
        self.assertIn(b"application/json", headers)
        self.assertEqual(await asyncio.wait_for(client.read(), 1), b'{"tag_name":"v1.12.0"}')
        self.releases.fetched -= 1801
        _, headers = await self.connect(accept=b"application/json")
        self.assertIn(b"503", headers)


if __name__ == "__main__":
    unittest.main()
