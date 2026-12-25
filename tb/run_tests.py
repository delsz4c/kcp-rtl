import argparse
import os
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

from cocotb.runner import get_runner


ROOT = Path(__file__).resolve().parents[1]
TESTS = {
    "kcp_arith": {
        "top": "kcp_arith_tb",
        "sources": ["rtl/common/kcp_pkg.sv", "tb/unit/kcp_arith_tb.sv"],
        "module": "test_kcp_arith",
    },
    "kcp_rto_estimator": {
        "top": "kcp_rto_estimator",
        "sources": ["rtl/common/kcp_pkg.sv", "rtl/common/kcp_rto_estimator.sv"],
        "module": "test_kcp_rto_estimator",
    },
    "kcp_rx_parser": {
        "top": "kcp_rx_parser",
        "sources": ["rtl/common/kcp_pkg.sv", "rtl/rx/kcp_rx_parser.sv"],
        "module": "test_kcp_rx_parser",
    },
    "kcp_rx_message": {
        "top": "kcp_rx_message",
        "sources": ["rtl/rx/kcp_rx_message.sv"],
        "module": "test_kcp_rx_message",
        "parameters": {
            "RCV_SLOTS": 128,
            "SEG_DEPTH": 128,
            "MSG_DEPTH": 16,
            "MAX_PAYLOAD_BYTES": 1376,
        },
    },
    "kcp_rx_reorder": {
        "top": "kcp_rx_reorder",
        "sources": ["rtl/common/kcp_pkg.sv", "rtl/rx/kcp_rx_reorder.sv"],
        "module": "test_kcp_rx_reorder",
        "parameters": {
            "RCV_SLOTS": 8,
            "ACK_DEPTH": 8,
            "PENDING_DEPTH": 8,
            "MAX_PAYLOAD_BYTES": 32,
        },
    },
    "kcp_rx_chain": {
        "top": "kcp_rx_chain_tb",
        "sources": [
            "rtl/common/kcp_pkg.sv",
            "rtl/rx/kcp_rx_reorder.sv",
            "rtl/rx/kcp_rx_message.sv",
            "rtl/rx/kcp_rx_stream.sv",
            "tb/unit/kcp_rx_chain_tb.sv",
        ],
        "module": "test_kcp_rx_chain",
        "parameters": {"RCV_SLOTS": 256, "MAX_PAYLOAD_BYTES": 1376},
    },
    "kcp_rx_core": {
        "top": "kcp_rx_core",
        "sources": [
            "rtl/common/kcp_pkg.sv",
            "rtl/rx/kcp_rx_parser.sv",
            "rtl/rx/kcp_rx_dispatch.sv",
            "rtl/rx/kcp_rx_reorder.sv",
            "rtl/rx/kcp_rx_message.sv",
            "rtl/rx/kcp_rx_stream.sv",
            "rtl/rx/kcp_rx_core.sv",
        ],
        "module": "test_kcp_rx_core",
        "parameters": {
            "RCV_SLOTS": 128,
            "ACK_DEPTH": 64,
            "EVENT_DEPTH": 64,
            "SEG_DEPTH": 128,
            "MSG_DEPTH": 16,
            "MAX_PAYLOAD_BYTES": 1376,
        },
    },
    "kcp_rx_core_jumbo": {
        "top": "kcp_rx_core",
        "sources": [
            "rtl/common/kcp_pkg.sv",
            "rtl/rx/kcp_rx_parser.sv",
            "rtl/rx/kcp_rx_dispatch.sv",
            "rtl/rx/kcp_rx_reorder.sv",
            "rtl/rx/kcp_rx_message.sv",
            "rtl/rx/kcp_rx_stream.sv",
            "rtl/rx/kcp_rx_core.sv",
        ],
        "module": "test_kcp_rx_core_jumbo",
        "parameters": {
            "RCV_SLOTS": 1024,
            "ACK_DEPTH": 512,
            "EVENT_DEPTH": 512,
            "PENDING_DEPTH": 512,
            "SEG_DEPTH": 128,
            "MSG_DEPTH": 16,
            "MAX_PAYLOAD_BYTES": 8976,
        },
    },
    "kcp_tx_segment": {
        "top": "kcp_tx_segment",
        "sources": ["rtl/tx/kcp_tx_segment.sv"],
        "module": "test_kcp_tx_segment",
    },
    "kcp_tx_ack_aggregate": {
        "top": "kcp_tx_ack_aggregate",
        "sources": ["rtl/tx/kcp_tx_ack_aggregate.sv"],
        "module": "test_kcp_tx_ack_aggregate",
        "parameters": {"MTU": 96},
    },
    "kcp_tx_ack_jumbo": {
        "top": "kcp_tx_ack_aggregate",
        "sources": ["rtl/tx/kcp_tx_ack_aggregate.sv"],
        "module": "test_kcp_tx_ack_jumbo",
        "parameters": {"MTU": 9000},
    },
    "kcp_tx_core": {
        "top": "kcp_tx_core_tb",
        "sources": [
            "rtl/common/kcp_pkg.sv",
            "rtl/common/kcp_rto_estimator.sv",
            "rtl/tx/kcp_tx_message.sv",
            "rtl/tx/kcp_tx_stream.sv",
            "rtl/tx/kcp_tx_window.sv",
            "rtl/tx/kcp_tx_payload.sv",
            "rtl/tx/kcp_tx_segment.sv",
            "rtl/tx/kcp_tx_ack_aggregate.sv",
            "rtl/tx/kcp_tx_probe.sv",
            "rtl/tx/kcp_tx_arbiter.sv",
            "rtl/tx/kcp_tx_core.sv",
            "tb/unit/kcp_tx_core_tb.sv",
        ],
        "module": "test_kcp_tx_core",
        "parameters": {"SND_SLOTS": 8, "MSS": 16, "MTU": 96},
    },
    "kcp_tx_top": {
        "top": "kcp_tx_top_tb",
        "sources": [
            "rtl/common/kcp_pkg.sv",
            "rtl/common/kcp_rto_estimator.sv",
            "rtl/rx/kcp_rx_parser.sv",
            "rtl/rx/kcp_rx_dispatch.sv",
            "rtl/rx/kcp_rx_reorder.sv",
            "rtl/rx/kcp_rx_message.sv",
            "rtl/rx/kcp_rx_stream.sv",
            "rtl/rx/kcp_rx_core.sv",
            "rtl/tx/kcp_tx_message.sv",
            "rtl/tx/kcp_tx_stream.sv",
            "rtl/tx/kcp_tx_window.sv",
            "rtl/tx/kcp_tx_payload.sv",
            "rtl/tx/kcp_tx_segment.sv",
            "rtl/tx/kcp_tx_ack_aggregate.sv",
            "rtl/tx/kcp_tx_probe.sv",
            "rtl/tx/kcp_tx_arbiter.sv",
            "rtl/tx/kcp_tx_core.sv",
            "rtl/kcp_session.sv",
            "tb/unit/kcp_tx_top_tb.sv",
        ],
        "module": "test_kcp_tx_top",
    },
    "kcp_stream_core": {
        "top": "kcp_stream_tb",
        "sources": [
            "rtl/common/kcp_pkg.sv",
            "rtl/common/kcp_rto_estimator.sv",
            "rtl/rx/kcp_rx_parser.sv",
            "rtl/rx/kcp_rx_dispatch.sv",
            "rtl/rx/kcp_rx_reorder.sv",
            "rtl/rx/kcp_rx_message.sv",
            "rtl/rx/kcp_rx_stream.sv",
            "rtl/rx/kcp_rx_core.sv",
            "rtl/tx/kcp_tx_message.sv",
            "rtl/tx/kcp_tx_stream.sv",
            "rtl/tx/kcp_tx_window.sv",
            "rtl/tx/kcp_tx_payload.sv",
            "rtl/tx/kcp_tx_segment.sv",
            "rtl/tx/kcp_tx_ack_aggregate.sv",
            "rtl/tx/kcp_tx_probe.sv",
            "rtl/tx/kcp_tx_arbiter.sv",
            "rtl/tx/kcp_tx_core.sv",
            "rtl/kcp_session.sv",
            "tb/unit/kcp_stream_tb.sv",
        ],
        "module": "test_kcp_stream_core",
    },
    "kcp_tx_normal": {
        "top": "kcp_tx_core_tb",
        "sources": [
            "rtl/common/kcp_pkg.sv",
            "rtl/common/kcp_rto_estimator.sv",
            "rtl/tx/kcp_tx_message.sv",
            "rtl/tx/kcp_tx_stream.sv",
            "rtl/tx/kcp_tx_window.sv",
            "rtl/tx/kcp_tx_payload.sv",
            "rtl/tx/kcp_tx_segment.sv",
            "rtl/tx/kcp_tx_ack_aggregate.sv",
            "rtl/tx/kcp_tx_probe.sv",
            "rtl/tx/kcp_tx_arbiter.sv",
            "rtl/tx/kcp_tx_core.sv",
            "tb/unit/kcp_tx_core_tb.sv",
        ],
        "module": "test_kcp_tx_normal",
        "parameters": {"SND_SLOTS": 8, "MSS": 16, "MTU": 96},
    },
}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("tests", nargs="*", choices=TESTS.keys())
    parser.add_argument("--simulator", default="icarus", choices=["icarus"])
    args = parser.parse_args()

    venv = ROOT / "tools" / "wsl-venv"
    if venv.exists():
        os.environ["VIRTUAL_ENV"] = str(venv)
        os.environ["PATH"] = str(venv / "bin") + os.pathsep + os.environ["PATH"]
    icarus = ROOT / "tools" / "icarus" / "bin"
    if icarus.exists():
        os.environ["PATH"] = str(icarus) + os.pathsep + os.environ["PATH"]
    os.environ["PYTHONPATH"] = os.pathsep.join([
        str(ROOT / "tb" / "unit"),
        str(ROOT / "model"),
        os.environ.get("PYTHONPATH", ""),
    ])
    for import_path in [ROOT / "tb" / "unit", ROOT / "model"]:
        if str(import_path) not in sys.path:
            sys.path.insert(0, str(import_path))

    for name in args.tests or TESTS:
        config = TESTS[name]
        build_dir = ROOT / "build" / name
        runner = get_runner(args.simulator)
        runner.build(
            verilog_sources=[ROOT / source for source in config["sources"]],
            hdl_toplevel=config["top"],
            build_dir=build_dir,
            parameters=config.get("parameters", {}),
            always=True,
        )
        results_path = runner.test(
            hdl_toplevel=config["top"],
            test_module=config["module"],
            test_dir=ROOT / "tb" / "unit",
            build_dir=build_dir,
            results_xml=str(build_dir / "results.xml"),
            extra_env={"PYTHONPATH": os.environ["PYTHONPATH"]},
        )
        results = ET.parse(results_path)
        failures = [
            case.attrib.get("name", "unnamed")
            for case in results.iter("testcase")
            if case.find("failure") is not None or case.find("error") is not None
        ]
        if failures:
            raise RuntimeError(f"{name} failed: {', '.join(failures)}")
        print(f"PASS: {name}")


if __name__ == "__main__":
    sys.exit(main())
