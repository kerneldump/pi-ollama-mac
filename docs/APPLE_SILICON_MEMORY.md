# Apple Silicon GPU Wired Memory Tuning (`iogpu.wired_limit_mb`)

On Apple Silicon Macs, the CPU, Metal GPU, macOS, your desktop apps, and the Podman Linux VM all share the same physical **unified memory** pool.

By default (`iogpu.wired_limit_mb=0`), macOS allows the Metal GPU to wire roughly **75% of total unified memory** (for example, **~96 GB** on a 128 GB Mac). That default is already optimal for 16 GB – 48 GB Macs and fits models up to ~90 GB on a 128 GB Mac (such as `qwen3.8-flash-next:125b-mlx` at ~78 GB).

Raising `iogpu.wired_limit_mb` is useful on **64 GB – 512 GB Macs** when a large model or long `128k–256k` context window barely exceeds the default 75% Metal ceiling while plenty of unified memory remains free.

---

## Sizing for `pi-ollama-mac` (All Apple Silicon Macs)

Unlike bare-host LLM setups where only macOS and Ollama share RAM, **`pi-ollama-mac` also runs a Podman Linux VM (`--memory 8192` = 8 GB)** alongside `Ollama.app`. During active sessions (`gopls`, `rust-analyzer`, `cargo test`, or `lean-check` loading Mathlib), the Podman VM uses 2–8 GB of physical RAM.

Because Metal **wired memory cannot be paged or swapped out**, always leave real headroom for **macOS (~8–14 GB) + the Podman VM (up to 8 GB)**:

$$\text{iogpu.wired\_limit\_mb} = \text{Desired GPU GiB} \times 1024$$

| Mac Unified Memory | macOS Default (~75%) | Recommended Limit *(leaves macOS + 8 GB VM)* | `iogpu.wired_limit_mb` | When Worth Changing? |
| :--- | :--- | :--- | :--- | :--- |
| **16 – 36 GB** | ~12 – 27 GB | Keep default | `0` | **Do not raise** — macOS and the Podman VM need the remaining 8–9 GB. |
| **48 GB** | ~36 GB | Keep default (~36 GB) | `0` | **Rarely** — default already leaves ~12 GB for macOS + Podman VM. |
| **64 GB** | ~48 GB | **50 GB** *(leaves 14 GB)* | `51200` | Only if a ~49 GB model + KV cache barely misses the 48 GB cap. |
| **96 GB** | ~72 GB | **78 – 80 GB** *(leaves 16–18 GB)* | `79872` – `81920` | **High value** — unlocks ~78 GB models (e.g., `qwen3.8-flash-next:125b-mlx`). |
| **128 GB** *(e.g., Mac Studio M5 Max)* | ~96 GB | **108 GB** *(heavy Lean/Rust VM)* or **112 GB** *(light VM)* | `110592` *(108 GB)* or `114688` *(112 GB)* | Unlocks **96–110 GB** models or `256k` contexts (`78 GB` models already fit default). |
| **192 GB** *(Ultra)* | ~144 GB | **170 GB** *(leaves 22 GB)* | `174080` | Unlocks 145–170 GB models and multi-model setups. |
| **256 – 512 GB** *(Ultra)* | ~192 – 384 GB | **`(Total_GB − 24)` GB** | `(Total_GB − 24) × 1024` | **High value** — default 75% otherwise leaves 64–128 GB unreachable by Metal. |

> [!CAUTION]
> Setting `iogpu.wired_limit_mb` close to 100% of total RAM risks severe memory pressure, UI freezes, or macOS kernel panics when Ollama, desktop apps, and the Podman VM compete for non-pageable wired memory. Start conservatively (e.g., `108 GB` / `110592` or `112 GB` / `114688` on a 128 GB Mac) and watch **Memory Pressure** in **Activity Monitor** on your first runs.

---

## 1. Inspect & Test Temporarily (128 GB Mac Example)

`sysctl` changes apply immediately without rebooting, and reset automatically on the next macOS reboot. Restart `Ollama.app` afterward so it detects the updated Metal working-set limit.

*(The examples below use **`114688`** — **112 GB** on a **128 GB Mac** such as a Mac Studio M5 Max, leaving 16 GB for macOS and light Podman VM workloads. Use **`110592`** for 108 GB if running heavy Lean/Mathlib checks, or substitute the value for your Mac's RAM tier from the table above.)*

```bash
# 1. Inspect the current value (0 means "use the macOS ~75% default"; also shown in 'make ollama-status')
sysctl iogpu.wired_limit_mb

# 2. Raise the limit temporarily (example: 112 GB = 112 * 1024 = 114688 MB on a 128 GB Mac)
sudo sysctl iogpu.wired_limit_mb=114688

# 3. Restart Ollama.app from the repo root so it picks up the new Metal limit
make restart-ollama
```

### Reset a Temporary Change Back to Default Immediately

```bash
# 0 restores the stock macOS ~75% limit (it does NOT mean "unlimited")
sudo sysctl iogpu.wired_limit_mb=0
make restart-ollama
```

---

## 2. Make It Permanent Across Reboots (`LaunchDaemon`)

`sudo sysctl` resets on every macOS reboot, and modern macOS releases do not reliably honor `/etc/sysctl.conf`. To persist the limit across reboots, install a system `LaunchDaemon` (replace `114688` if your Mac uses a different tier from the table above):

```bash
sudo tee /Library/LaunchDaemons/com.local.iogpu-wired-limit.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.local.iogpu-wired-limit</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/sbin/sysctl</string>
        <string>iogpu.wired_limit_mb=114688</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
EOF

sudo chown root:wheel /Library/LaunchDaemons/com.local.iogpu-wired-limit.plist
sudo chmod 644 /Library/LaunchDaemons/com.local.iogpu-wired-limit.plist
sudo launchctl bootstrap system /Library/LaunchDaemons/com.local.iogpu-wired-limit.plist

# Restart Ollama.app so the running server sees the new limit immediately
make restart-ollama
```

---

## 3. Remove the `LaunchDaemon` & Reset Completely to Stock Default

To undo the persisted setting and return macOS and `Ollama.app` to stock behavior:

```bash
sudo launchctl bootout system /Library/LaunchDaemons/com.local.iogpu-wired-limit.plist
sudo rm -f /Library/LaunchDaemons/com.local.iogpu-wired-limit.plist
sudo sysctl iogpu.wired_limit_mb=0
make restart-ollama

# Confirm it returned to 0 (stock macOS default)
sysctl iogpu.wired_limit_mb
```

---

## Caveats & Verification Notes

- **Undocumented Apple tunable:** Apple does not officially document `iogpu.wired_limit_mb`. It has worked from **macOS Sonoma 14 through Tahoe 26** (older macOS releases used `debug.iogpu.wired_limit` in bytes) and could be renamed or removed in a future macOS update. If `sysctl` ever prints `unknown oid`, check whether Apple renamed the key.
- **Re-check after macOS updates:** After major or minor macOS upgrades, run `sysctl iogpu.wired_limit_mb` (or `make ollama-status`) to confirm your `LaunchDaemon` value still applies.
- **`0` means stock default, not unlimited:** Setting `iogpu.wired_limit_mb=0` always returns macOS to its built-in ~75% Metal wired-memory cap.
- **Verify Ollama sees the new ceiling:** After running `make restart-ollama` and loading a model, inspect `~/.ollama/logs/server.log` (or `ollama ps`) to confirm the Metal/MLX backend reports the expanded working-set budget (`recommendedMaxWorkingSetSize`) and `100% GPU` offload.
- **Account for KV cache + parallel slots:** Total GPU memory is **model weights + (`context_length × OLLAMA_NUM_PARALLEL` KV cache)**. A model whose raw weights barely fit under your wired limit can still exceed it once a `128k–256k` context fills up.
