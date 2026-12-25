#!/bin/bash
set -eo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "${SCRIPT_DIR}/.." && pwd)
MODE=${1:-rtl}
SIM_ARGS=("${@:2}")

if [ "$MODE" != "rtl" ] && [ "$MODE" != "gls" ]; then
    echo "[ERROR] Unsupported simulation mode: '${MODE}'. Usage: $0 [rtl|gls]" >&2
    exit 1
fi

echo "=========================================================="
echo " Running Verification Simulation for RISC-V PicoRV32"
echo " Mode:     ${MODE}"
echo " Options:  ${SIM_ARGS[*]:-None}"
echo "=========================================================="

# Ensure default firmware.hex exists if not already present
if [ ! -f "${REPO_ROOT}/sw/firmware.hex" ]; then
    echo "[INFO] sw/firmware.hex not found. Generating default image..."
    python3 "${REPO_ROOT}/sw/make_hex.py" "${REPO_ROOT}/sw/firmware.hex" 2>/dev/null || python "${REPO_ROOT}/sw/make_hex.py" "${REPO_ROOT}/sw/firmware.hex"
fi

if command -v iverilog &> /dev/null; then
    SIM_LOG=$(mktemp)
    trap 'rm -f "${SCRIPT_DIR}/simv" "${SIM_LOG}"' EXIT

    if [ "$MODE" == "rtl" ]; then
        echo "[INFO] Compiling RTL simulation..."
        iverilog -o "${SCRIPT_DIR}/simv" \
            -s picorv32_tb \
            "${REPO_ROOT}/src/picorv32a.v" \
            "${SCRIPT_DIR}/picorv32_tb.v"
    elif [ "$MODE" == "gls" ]; then
        echo "[INFO] Compiling Gate-Level Simulation (GLS)..."
        PDK_ROOT=${PDK_ROOT:-$HOME/.ciel}
        if [ ! -d "$PDK_ROOT/sky130A" ] && [ -d "$HOME/.volare/sky130A" ]; then
            PDK_ROOT="$HOME/.volare"
        fi
        STD_CELL_VERILOG="${PDK_ROOT}/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v"
        PRIMITIVES_VERILOG="${PDK_ROOT}/sky130A/libs.ref/sky130_fd_sc_hd/verilog/primitives.v"

        if [ ! -f "$PRIMITIVES_VERILOG" ] || [ ! -f "$STD_CELL_VERILOG" ]; then
            echo "[ERROR] Sky130 standard cell verilog model not found under ${PDK_ROOT}/sky130A" >&2
            exit 1
        fi

        iverilog -o "${SCRIPT_DIR}/simv" \
            -DFUNCTIONAL -DUSE_POWER_PINS -DGLS -DUNIT_DELAY=#1 \
            -s picorv32_tb \
            "$PRIMITIVES_VERILOG" \
            "$STD_CELL_VERILOG" \
            "${REPO_ROOT}/results/picorv32.v" \
            "${SCRIPT_DIR}/picorv32_tb.v"
    fi

    echo "[INFO] Executing simulation binary..."
    cd "${REPO_ROOT}"
    vvp "${SCRIPT_DIR}/simv" "${SIM_ARGS[@]}" | tee "${SIM_LOG}"
    if ! grep -q "\[SIMULATION SUCCESS\]" "${SIM_LOG}"; then
        echo "[ERROR] Simulation did not report [SIMULATION SUCCESS]." >&2
        exit 1
    fi
else
    echo "iverilog not found in host PATH. Running inside OpenLane Docker container..."
    DOCKER_IMAGE="ghcr.io/the-openroad-project/openlane:ff5509f65b17bfa4068d5336495ab1718987ff69-amd64"
    SIM_LOG=$(mktemp)
    trap 'rm -f "${SIM_LOG}"' EXIT

    if [ "$MODE" == "rtl" ]; then
        docker run --rm \
            -v "${REPO_ROOT}:/work" \
            -w /work \
            "$DOCKER_IMAGE" \
            sh -c 'iverilog -o /tmp/simv -s picorv32_tb /work/src/picorv32a.v /work/tb/picorv32_tb.v && vvp /tmp/simv "$@" && rm -f /tmp/simv' _ "${SIM_ARGS[@]}" | tee "${SIM_LOG}"
    elif [ "$MODE" == "gls" ]; then
        docker run --rm \
            -v "${REPO_ROOT}:/work" \
            -w /work \
            "$DOCKER_IMAGE" \
            sh -c 'iverilog -o /tmp/simv -DFUNCTIONAL -DUSE_POWER_PINS -DGLS -DUNIT_DELAY=#1 -s picorv32_tb /openlane/pdks/sky130A/libs.ref/sky130_fd_sc_hd/verilog/primitives.v /openlane/pdks/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v /work/results/picorv32.v /work/tb/picorv32_tb.v && vvp /tmp/simv "$@" && rm -f /tmp/simv' _ "${SIM_ARGS[@]}" | tee "${SIM_LOG}"
    fi

    if ! grep -q "\[SIMULATION SUCCESS\]" "${SIM_LOG}"; then
        echo "[ERROR] Simulation did not report [SIMULATION SUCCESS]." >&2
        exit 1
    fi
fi
