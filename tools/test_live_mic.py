"""Exercise the real iOS sender against a copied receiver and synthetic count-only sink."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import time
import uuid


def main(args):
    output = Path(args.output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    result_bundle = output / "LiveMicTests.xcresult"
    if result_bundle.exists():
        raise RuntimeError("Choose a fresh output directory; the result bundle already exists")
    receiver = Path(args.receiver).resolve(strict=True)
    requirements = Path(args.requirements).resolve(strict=True)
    products = Path(args.products).resolve(strict=True)
    originals = list(products.glob("DuoRemote_*.xctestrun"))
    if len(originals) != 1:
        raise RuntimeError("Expected one DuoRemote xctestrun from build-for-testing")
    copied_receiver = output / "receiver.py"
    shutil.copyfile(receiver, copied_receiver)
    info = output / "fixture-info.json"
    info.unlink(missing_ok=True)
    generated = products / ("LiveMicFixture-" + uuid.uuid4().hex + ".xctestrun")
    with (output / "fixture.log").open("w") as fixture_log:
        process = subprocess.Popen([
            "uv", "run", "--offline", "--isolated", "--with-requirements", str(requirements),
            "python", str(Path(__file__).with_name("live_mic_fixture.py")),
            "--receiver", str(copied_receiver), "--info", str(info),
        ], stdout=fixture_log, stderr=subprocess.STDOUT,
            env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})
        try:
            deadline = time.monotonic() + 15
            while not info.exists():
                if process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("The disposable fixture did not become ready; inspect fixture.log")
                time.sleep(0.05)
            endpoints = json.loads(info.read_text())
            run = plistlib.loads(originals[0].read_bytes())
            targets = [target for cfg in run.get("TestConfigurations", []) for target in cfg.get("TestTargets", [])]
            if not targets:
                targets = [value for key, value in run.items() if key != "__xctestrun_metadata__"]
            for target in targets:
                environment = target.setdefault("EnvironmentVariables", {})
                environment.update(DUO_MIC_FIXTURE_WS=endpoints["ws"], DUO_MIC_FIXTURE_HTTP=endpoints["http"])
                if args.render_dir:
                    renders = Path(args.render_dir).resolve()
                    renders.mkdir(parents=True, exist_ok=True)
                    environment["DUO_RENDER_DIR"] = str(renders)
            generated.write_bytes(plistlib.dumps(run))
            command = [
                "xcodebuild", "test-without-building", "-xctestrun", str(generated),
                "-destination", "platform=iOS Simulator,id=" + args.simulator,
                "-parallel-testing-enabled", "NO", "-resultBundlePath", str(result_bundle),
            ]
            (output / "command.json").write_text(json.dumps(command, indent=2))
            with (output / "tests.log").open("w") as log:
                result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT)
            (output / "exit.json").write_text(json.dumps({"exit_code": result.returncode}))
            return result.returncode
        finally:
            generated.unlink(missing_ok=True)
            if process.poll() is None:
                process.send_signal(signal.SIGINT)
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--receiver", required=True, help="Companion receiver.py to copy, never its installed listener")
    parser.add_argument("--requirements", required=True, help="Companion's pinned Python requirements")
    parser.add_argument("--products", required=True, help="DerivedData/Build/Products from build-for-testing")
    parser.add_argument("--simulator", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--render-dir", help="Optional source-render screenshot output, without physical fold evidence")
    raise SystemExit(main(parser.parse_args()))
