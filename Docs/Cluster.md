# Thunderbolt cluster test

The alpha uses model parallelism. Each participating Mac has a separate address space, holds its shard in unified memory, and exchanges data with other ranks. Every Mac still needs disk space for a complete local copy of the model. The Mac that starts the cluster runs the server. It can [share the model](Network.md) over HTTPS with other devices on a trusted network. Its local HTTP service stays on loopback. Each Mac keeps its own memory.

## Requirements

- Two or more trusted Thunderbolt 5 Macs with macOS 26.2 or later, appropriate cables, RDMA enabled, and one direct link per pair for the JACCL mesh. Check [Apple's MLX distributed setup](https://ml-explore.github.io/mlx/build/html/usage/distributed.html) for supported topology and the Recovery step. MLX Pro does not change system security settings.
- Install the same MLX Pro build under ~/Applications or /Applications on every Mac. Use the same user account that prepared that Mac's runtime and model library when connecting by SSH. Each peer needs an identical model revision downloaded through MLX Pro. The launcher checks the recorded revision. It does not copy weights.
- Configure trusted Remote Login, key-based SSH and verified host keys before using the launcher. It uses batch mode, disables agent forwarding, and requires strict host-key checks. Use a private network. The coordination address and port 32323 must be reachable from the other Macs. The HTTP session key authenticates the local API only.
- Each node must be able to load its own shard. Tensor splitting needs support in the selected architecture and a compatible attention head count. Pipeline splitting needs an indexed checkpoint and a model with pipeline support. Adapters are not used in cluster mode.

## Connect two Macs

1. Open **Cluster** on both Macs. Check the cable and click **Rescan**. Note the port for each end of the cable.
2. On the first Mac, choose **Two Macs**. Pick the address the other Mac can reach and the port on this Mac.
3. Enter the other Mac’s SSH login and port. Choose the model and click **Start Cluster**. Check the name before you connect.
4. Open **Chat** to ask a question or **Server** to share the model. The other Mac helps with the work. Only the first Mac serves apps.

## Use a file for two or more Macs

In **Cluster**, choose **Use a file**, then **Save Template**. Edit the [example](../Runtime/hosts.json) with actual addresses and ports. The ssh value of the first entry must be 127.0.0.1, which selects local launch. Its ips array must start with the coordinator's LAN IP. The other ssh entries identify trusted user@host destinations. The RDMA array at row i and column j names the local RDMA interface on i that connects to j. The diagonal is null. Use the actual per-peer ports from the MLX distributed configuration tools.

Import the map and review the listed hosts. The app snapshots the imported configuration for this launch. Select the model split, choose **Start Cluster** and confirm the peers. The app runs a local worker and starts remote workers via SSH using the same MLX rank, coordinator and device-map conventions as the [MLX launcher](https://github.com/ml-explore/mlx/blob/v0.33.0/python/mlx/_distributed_utils/launch.py). The coordinator distributes token IDs through MLX collectives. Sharing stays off until you start it on the first Mac. Configure [MCP tools and API user grants](Tools.md) there. Each call runs only on the coordinator. Other ranks process prompt tokens, including tool arguments and results. They do not receive connection credentials or user key hashes.

## Physical acceptance test still required

1. Check that **Rescan** lists the connected ports on both Macs and confirm the SSH peer list.
2. Compare a short deterministic answer on one Mac with the same base model in two-Mac tensor mode. Check memory on both machines and the reported rank count.
3. Repeat with an indexed pipeline-compatible model. Use a model large enough to demonstrate aggregate capacity after the small tests pass.
4. Test a wrong model revision, an unavailable peer and a dropped cable. Confirm the job fails closed and the other workers exit. Check the listening port and worker processes on both Macs after stopping.
5. Record model revision, active ports, prefill time, generated tokens per second, peak memory per Mac and any stalls. Do not extrapolate from the single-device loopback test.

The automated ring test runs two real MLX processes on one Mac. It verifies tensor sharding and repeated chat requests without testing physical RDMA, remote SSH, or pipeline performance.
