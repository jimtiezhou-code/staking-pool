// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Script, console} from "forge-std/Script.sol";
import {KKToken} from "../src/KKToken.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {StakingPool} from "../src/StakingPool.sol";

/**
 * @title Deploy StakingPool
 * @notice 一键部署 StakingPool 及相关合约
 *
 * 部署流程：
 *   1. 部署 KKToken（挖矿奖励代币）
 *   2. 部署 MockLendingPool（模拟借贷市场）
 *   3. 部署 StakingPool（质押池）
 *   4. 将 KKToken 的 owner 转移给 StakingPool
 *
 * 使用方法：
 *   # 本地部署（Anvil）
 *   forge script script/Deploy.s.sol --rpc-url http://localhost:8545 --broadcast
 *
 *   # 测试网部署
 *   forge script script/Deploy.s.sol --rpc-url <testnet_rpc> --private-key <key> --broadcast
 *
 *   # 模拟运行（不实际部署）
 *   forge script script/Deploy.s.sol
 */
contract DeployScript is Script {
    function run() external {
        // 从 .env 文件或环境变量获取部署者私钥
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");

        vm.startBroadcast(deployerPrivateKey);

        // ============ Step 1: 部署 KKToken ============
        KKToken kkToken = new KKToken();
        console.log("KKToken deployed at:", address(kkToken));

        // ============ Step 2: 部署 MockLendingPool ============
        MockLendingPool lendingPool = new MockLendingPool();
        console.log("MockLendingPool deployed at:", address(lendingPool));

        // ============ Step 3: 部署 StakingPool ============
        StakingPool stakingPool = new StakingPool(address(kkToken), address(lendingPool));
        console.log("StakingPool deployed at:", address(stakingPool));

        // ============ Step 4: 转移 KKToken owner ============
        // StakingPool 需要 owner 权限来 mint KK Token 作为奖励
        kkToken.transferOwnership(address(stakingPool));
        console.log("KKToken ownership transferred to StakingPool");

        vm.stopBroadcast();

        // ============ 部署摘要 ============
        console.log("\n=== Deployment Summary ===");
        console.log("Chain ID:      ", block.chainid);
        console.log("Deployer:      ", vm.addr(deployerPrivateKey));
        console.log("KKToken:       ", address(kkToken));
        console.log("LendingPool:   ", address(lendingPool));
        console.log("StakingPool:   ", address(stakingPool));
        console.log("Reward/block:  ", stakingPool.REWARD_PER_BLOCK() / 1e18, "KK");
        console.log("\nNext steps:");
        console.log("  Stake: cast send <stakingPool> 'stake()' --value 1ether --private-key <key>");
        console.log("  Claim: cast send <stakingPool> 'claim()' --private-key <key>");
        console.log("  Check: cast call <stakingPool> 'pendingReward(address)(uint256)' <user>");
    }
}
