"""Disposable loopback receiver with a fake sink and count-only test control."""
import argparse
import asyncio
import importlib.util
import json
from pathlib import Path
import time

TOKEN = "synthetic-test-only-ABCDEFGHIJKLMNOPQRSTUVWXYZ"


async def main(receiver_path, info_path):
    spec = importlib.util.spec_from_file_location("fixture_receiver", receiver_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    counts = {}

    def reset():
        counts.clear()
        counts.update(connections=0, opens=0, stops=0, burst1_frames=0,
                      silence_frames=0, burst2_frames=0, unexpected_frames=0)

    reset()

    class Sink:
        def __init__(self):
            self.open = False

        async def start(self):
            self.open = True
            counts["opens"] += 1

        async def write(self, frame):
            assert self.open
            if frame == bytes([1]) * 640:
                counts["burst1_frames"] += 1
                counts["last_burst1_time"] = time.monotonic()
            elif frame == bytes(640):
                counts["silence_frames"] += 1
            elif frame == bytes([2]) * 640:
                counts["burst2_frames"] += 1
                counts.setdefault("first_burst2_time", time.monotonic())
            else:
                counts["unexpected_frames"] += 1
                raise RuntimeError("Only synthetic fixture frames are accepted")

        async def stop(self):
            if self.open:
                self.open = False
                counts["stops"] += 1

    class Receiver(module.Receiver):
        async def handle(self, ws):
            counts["connections"] += 1
            try:
                await super().handle(ws)
            finally:
                counts["last_close_code"] = ws.close_code

    receiver = Receiver(TOKEN, Sink)
    async with receiver.listen(0) as server:
        ws_port = server.sockets[0].getsockname()[1]

        async def control(reader, writer):
            try:
                async with asyncio.timeout(2):
                    request = await reader.readline()
                    for _ in range(40):
                        line = await reader.readline()
                        if line in (b"\r\n", b"\n", b""):
                            break
                    if request.startswith(b"POST /reset ") and not receiver.active:
                        reset()
                    elif not request.startswith(b"GET /stats "):
                        raise RuntimeError("Invalid fixture control request")
                    result = {key: value for key, value in counts.items() if not key.endswith("_time")}
                    result["active"] = receiver.active
                    before = counts.get("last_burst1_time")
                    after = counts.get("first_burst2_time")
                    result["pause_seconds"] = round(after - before, 3) if before and after else None
                    data = json.dumps(result).encode()
                    writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: "
                                 + str(len(data)).encode() + b"\r\n\r\n" + data)
                    await writer.drain()
            finally:
                writer.close()
                await writer.wait_closed()

        async with await asyncio.start_server(control, "127.0.0.1", 0) as control_server:
            http_port = control_server.sockets[0].getsockname()[1]
            Path(info_path).write_text(json.dumps({
                "ws": f"ws://127.0.0.1:{ws_port}/v1/live-mic",
                "http": f"http://127.0.0.1:{http_port}",
            }))
            await asyncio.Future()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--receiver", required=True)
    parser.add_argument("--info", required=True)
    args = parser.parse_args()
    try:
        asyncio.run(main(args.receiver, args.info))
    except KeyboardInterrupt:
        pass
