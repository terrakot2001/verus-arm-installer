# Terra SBC R1 — rspi2 pilot

Raspberry Pi 5 Model B, Raspberry Pi OS Lite 64-bit, hostname `rspi2`, user `terrakot`. Only this pilot may be installed. No modifications to other boards, Android or existing Verus nodes.

Download the six files in this directory from the same commit, verify `sha256sum -c SHA256SUMS`, then execute `python3 install.py` as a regular user. The installer asks for your public Verus wallet, checks sensors and power, downloads pinned Primo ARM Miner 1.1.1 for Linux AArch64 and verifies the publisher checksum and version before starting an enabled user controller in OBSERVE_ONLY mode. Mining stays disarmed until explicit start.

Control: `python3 ~/.local/share/terra-sbc/ctl.py status`, `start`, `stop`, `restart`. Stop disarms persistent auto mining, but leaves temperature monitoring running. After thermal/power/sensor lockout, physical local console and inspection required. No kernel changes, no overclock, no full OS upgrade. 24 h pilot before expansion.

Panel extension for PC is distributed separately as the verified Terra Farm SBC R1 package. No wallet address, credentials or private keys in this repository. No miner binaries included.
