// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Test, console} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {KKToken} from "../src/KKToken.sol";
import {MockLendingPool} from "../src/MockLendingPool.sol";
import {StakingPool} from "../src/StakingPool.sol";
import {ILendingPool} from "../src/interfaces/ILendingPool.sol";

/**
 * @title StakingPool 测试套件
 * @notice 全面测试质押挖矿合约的各项功能
 *
 * 测试覆盖：
 * - 部署和初始化
 * - 质押（stake）
 * - 领取奖励（claim）
 * - 提取质押（withdraw）
 * - 紧急提现（emergencyWithdraw）
 * - 借贷市场利息集成
 * - 多用户场景
 * - 边界条件
 */
contract StakingPoolTest is Test {
    // ============ 合约实例 ============
    KKToken public kkToken;
    MockLendingPool public lendingPool;
    StakingPool public stakingPool;

    // ============ 测试账户 ============
    address public alice = address(0x1);
    address public bob = address(0x2);
    address public charlie = address(0x3);
    address public deployer = address(0x999);

    // ============ 常量 ============
    uint256 public constant INITIAL_ETH = 100 ether;
    uint256 public constant REWARD_PER_BLOCK = 10 ether;

    // ============ 事件签名 ============
    event Staked(address indexed user, uint256 amount, uint256 lpShares);
    event Withdrawn(address indexed user, uint256 amount, uint256 lpShares, uint256 interest);
    event RewardClaimed(address indexed user, uint256 amount);
    event PoolUpdated(uint256 blocksElapsed, uint256 newRewards, uint256 accRewardPerShare);

    // ============ Setup ============

    function setUp() public {
        // 给测试账户充值 ETH
        vm.deal(alice, INITIAL_ETH);
        vm.deal(bob, INITIAL_ETH);
        vm.deal(charlie, INITIAL_ETH);
        vm.deal(deployer, INITIAL_ETH);

        // 部署合约
        vm.startPrank(deployer);
        kkToken = new KKToken();
        lendingPool = new MockLendingPool();
        stakingPool = new StakingPool(address(kkToken), address(lendingPool));

        // 将 KKToken 的 owner 设为 StakingPool（这样 StakingPool 可以 mint KK）
        kkToken.transferOwnership(address(stakingPool));
        vm.stopPrank();
    }

    // ============================================================
    // 测试 1: 部署和初始状态
    // ============================================================

    function test_Deployment_InitialState() public view {
        assertEq(address(stakingPool.kkToken()), address(kkToken));
        assertEq(address(stakingPool.lendingPool()), address(lendingPool));
        assertEq(stakingPool.totalStaked(), 0);
        assertEq(stakingPool.accRewardPerShare(), 0);
        // 初始 lastBlock 应为部署时的区块号
        assertGt(stakingPool.lastBlock(), 0);
    }

    function test_Deployment_KKTokenOwnerIsStakingPool() public view {
        assertEq(kkToken.owner(), address(stakingPool));
    }

    // ============================================================
    // 测试 2: 质押
    // ============================================================

    function test_Stake_SingleUser() public {
        uint256 stakeAmount = 10 ether;

        vm.prank(alice);
        stakingPool.stake{value: stakeAmount}();

        // 验证用户状态
        (uint256 amount, , uint256 lpShares) = stakingPool.userInfo(alice);
        assertEq(amount, stakeAmount, "staked amount mismatch");
        assertGt(lpShares, 0, "should have lp shares");

        // 验证 totalStaked
        assertEq(stakingPool.totalStaked(), stakeAmount);

        // 验证 ETH 已转入借贷市场
        assertGt(lendingPool.sharesOf(address(stakingPool)), 0);
    }

    function test_Stake_ZeroAmount_Reverts() public {
        vm.prank(alice);
        vm.expectRevert("StakingPool: zero stake");
        stakingPool.stake{value: 0}();
    }

    function test_Stake_MultipleUsers() public {
        uint256 aliceStake = 10 ether;
        uint256 bobStake = 20 ether;

        vm.prank(alice);
        stakingPool.stake{value: aliceStake}();

        vm.prank(bob);
        stakingPool.stake{value: bobStake}();

        assertEq(stakingPool.totalStaked(), aliceStake + bobStake);

        (uint256 aliceAmount, , ) = stakingPool.userInfo(alice);
        (uint256 bobAmount, , ) = stakingPool.userInfo(bob);
        assertEq(aliceAmount, aliceStake);
        assertEq(bobAmount, bobStake);
    }

    function test_Stake_IncrementsLpShares() public {
        // Alice stakes
        vm.prank(alice);
        stakingPool.stake{value: 10 ether}();

        uint256 sharesAfterFirst = lendingPool.sharesOf(address(stakingPool));

        // Alice stakes again
        vm.prank(alice);
        stakingPool.stake{value: 5 ether}();

        uint256 sharesAfterSecond = lendingPool.sharesOf(address(stakingPool));
        assertGt(sharesAfterSecond, sharesAfterFirst, "lp shares should increase");
    }

    // ============================================================
    // 测试 3: 领取奖励
    // ============================================================

    function test_Claim_RewardsAfterBlocks() public {
        // Alice 质押 10 ETH
        vm.prank(alice);
        stakingPool.stake{value: 10 ether}();

        // 前进 5 个区块
        vm.roll(block.number + 5);

        // Alice 领取奖励
        uint256 balanceBefore = kkToken.balanceOf(alice);
        vm.prank(alice);
        stakingPool.claim();
        uint256 balanceAfter = kkToken.balanceOf(alice);

        // 5 个区块 × 10 KK/block = 50 KK
        assertEq(balanceAfter - balanceBefore, 50 ether, "should get 50 KK for 5 blocks");
    }

    function test_Claim_NoRewardsWhenNoStake() public {
        vm.prank(alice);
        vm.expectRevert("StakingPool: no pending rewards");
        stakingPool.claim();
    }

    function test_Claim_MultipleClaims() public {
        // Alice 质押
        vm.prank(alice);
        stakingPool.stake{value: 10 ether}();

        // 前进 3 个区块 → 领取第一次
        vm.roll(block.number + 3);
        vm.prank(alice);
        stakingPool.claim();
        assertEq(kkToken.balanceOf(alice), 30 ether, "first claim: 30 KK");

        // 前进 2 个区块 → 领取第二次
        vm.roll(block.number + 2);
        vm.prank(alice);
        stakingPool.claim();
        assertEq(kkToken.balanceOf(alice), 50 ether, "second claim: 50 KK total");
    }

    function test_Claim_UpdatedOnStake() public {
        // Alice 质押
        vm.prank(alice);
        stakingPool.stake{value: 10 ether}();

        // 前进 5 个区块
        vm.roll(block.number + 5);

        // Alice 再次质押（这会触发 claim）
        uint256 balanceBefore = kkToken.balanceOf(alice);
        vm.prank(alice);
        stakingPool.stake{value: 5 ether}();
        uint256 balanceAfter = kkToken.balanceOf(alice);

        // 应该自动结算了 5 个区块的奖励 = 50 KK
        assertEq(balanceAfter - balanceBefore, 50 ether, "auto-claimed 50 KK on second stake");
    }

    // ============================================================
    // 测试 4: 多用户公平分配
    // ============================================================

    function test_FairDistribution_TwoUsers_DifferentStakes() public {
        // Alice 质押 10 ETH，Bob 质押 30 ETH（共 40 ETH）
        vm.prank(alice);
        stakingPool.stake{value: 10 ether}();

        vm.prank(bob);
        stakingPool.stake{value: 30 ether}();

        // 前进 10 个区块 → 产出 100 KK
        vm.roll(block.number + 10);

        // Alice 领取
        vm.prank(alice);
        stakingPool.claim();

        // Bob 领取
        vm.prank(bob);
        stakingPool.claim();

        // Alice 占 10/40 = 25%，应得 25 KK
        // Bob 占 30/40 = 75%，应得 75 KK
        uint256 aliceReward = kkToken.balanceOf(alice);
        uint256 bobReward = kkToken.balanceOf(bob);

        // 允许 1 wei 的精度误差
        assertApproxEqAbs(aliceReward, 25 ether, 1, "alice: 25% of 100 KK");
        assertApproxEqAbs(bobReward, 75 ether, 1, "bob: 75% of 100 KK");
    }

    function test_FairDistribution_StakeAtDifferentTimes() public {
        // Alice 先质押（前 5 个区块只有她一个人）
        vm.prank(alice);
        stakingPool.stake{value: 10 ether}();

        // 前进 5 个区块
        vm.roll(block.number + 5);

        // Bob 加入（此时开始共享奖励）
        vm.prank(bob);
        stakingPool.stake{value: 10 ether}();

        // 再前进 5 个区块
        vm.roll(block.number + 5);

        // Alice 领取
        vm.prank(alice);
        stakingPool.claim();

        // Bob 领取
        vm.prank(bob);
        stakingPool.claim();

        uint256 aliceReward = kkToken.balanceOf(alice);
        uint256 bobReward = kkToken.balanceOf(bob);

        // Alice:
        //   前 5 区块（独占）：5 × 10 = 50 KK
        //   后 5 区块（共享 50%）：5 × 10 × 0.5 = 25 KK
        //   总计 ≈ 75 KK
        assertApproxEqAbs(aliceReward, 75 ether, 2, "alice should get ~75 KK");

        // Bob:
        //   后 5 区块（共享 50%）：5 × 10 × 0.5 = 25 KK
        assertApproxEqAbs(bobReward, 25 ether, 2, "bob should get ~25 KK");
    }

    // ============================================================
    // 测试 5: 提取质押
    // ============================================================

    function test_Withdraw_Full() public {
        uint256 stakeAmount = 10 ether;

        vm.prank(alice);
        stakingPool.stake{value: stakeAmount}();

        // 前进 5 个区块
        vm.roll(block.number + 5);

        // 记录提取前的余额
        uint256 ethBefore = alice.balance;
        uint256 kkBefore = kkToken.balanceOf(alice);

        // 全部提取
        vm.prank(alice);
        stakingPool.withdraw(stakeAmount);

        uint256 ethAfter = alice.balance;
        uint256 kkAfter = kkToken.balanceOf(alice);

        // ETH 应该返回（可能略少，因为借贷市场可能有利率波动）
        assertApproxEqAbs(ethAfter - ethBefore, stakeAmount, 0.01 ether, "should get staked ETH back");

        // 应该收到了 5 × 10 = 50 KK 的奖励
        assertEq(kkAfter - kkBefore, 50 ether, "should get 50 KK reward");

        // totalStaked 应为 0
        assertEq(stakingPool.totalStaked(), 0);

        // 用户状态应清零
        (uint256 amount, , uint256 lpShares) = stakingPool.userInfo(alice);
        assertEq(amount, 0);
        assertEq(lpShares, 0);
    }

    function test_Withdraw_Partial() public {
        uint256 stakeAmount = 10 ether;

        vm.prank(alice);
        stakingPool.stake{value: stakeAmount}();

        // 提取一半
        uint256 withdrawAmount = 5 ether;
        vm.prank(alice);
        stakingPool.withdraw(withdrawAmount);

        (uint256 amount, , uint256 lpShares) = stakingPool.userInfo(alice);
        assertApproxEqAbs(amount, stakeAmount - withdrawAmount, 0.01 ether, "amount should be ~5 ether");
        assertGt(lpShares, 0, "should still have some lp shares");
        assertApproxEqAbs(stakingPool.totalStaked(), stakeAmount - withdrawAmount, 2, "totalStaked ~5 ether");
    }

    function test_Withdraw_Insufficient_Reverts() public {
        vm.prank(alice);
        stakingPool.stake{value: 5 ether}();

        vm.prank(alice);
        vm.expectRevert("StakingPool: insufficient stake");
        stakingPool.withdraw(10 ether);
    }

    function test_Withdraw_ZeroAmount_Reverts() public {
        vm.prank(alice);
        vm.expectRevert("StakingPool: zero withdraw");
        stakingPool.withdraw(0);
    }

    // ============================================================
    // 测试 6: 紧急提现
    // ============================================================

    function test_EmergencyWithdraw() public {
        uint256 stakeAmount = 10 ether;

        vm.prank(alice);
        stakingPool.stake{value: stakeAmount}();

        // 前进区块（产生奖励但不领取）
        vm.roll(block.number + 10);

        uint256 ethBefore = alice.balance;
        uint256 kkBefore = kkToken.balanceOf(alice);

        // 紧急提现（不领奖励）
        vm.prank(alice);
        stakingPool.emergencyWithdraw();

        uint256 ethAfter = alice.balance;
        uint256 kkAfter = kkToken.balanceOf(alice);

        // 拿回了 ETH 本金
        assertApproxEqAbs(ethAfter - ethBefore, stakeAmount, 0.01 ether);

        // 没有拿到任何 KK
        assertEq(kkAfter - kkBefore, 0, "no KK reward on emergency withdraw");

        // 状态清零
        (uint256 amount, , uint256 lpShares) = stakingPool.userInfo(alice);
        assertEq(amount, 0);
        assertEq(lpShares, 0);
    }

    // ============================================================
    // 测试 7: 借贷市场利息
    // ============================================================

    function test_LendingInterest_AccruesAndWithdrawn() public {
        uint256 stakeAmount = 10 ether;

        // Alice 质押
        vm.prank(alice);
        stakingPool.stake{value: stakeAmount}();

        // 向借贷市场添加利息（模拟借款人支付利息）
        vm.prank(deployer);
        lendingPool.addInterest{value: 1 ether}();

        // 现在 share price > 1，所以 Alice 提取时会拿到更多 ETH
        uint256 ethBefore = alice.balance;

        vm.prank(alice);
        stakingPool.withdraw(stakeAmount);

        uint256 ethAfter = alice.balance;
        uint256 ethReceived = ethAfter - ethBefore;

        // 应该收到 > 原始质押金额（因为有利息）
        assertGt(ethReceived, stakeAmount, "should receive interest on top of principal");
    }

    function test_LendingInterest_SharedAmongAllStakers() public {
        // Alice 存 5 ETH, Bob 存 5 ETH
        vm.prank(alice);
        stakingPool.stake{value: 5 ether}();

        vm.prank(bob);
        stakingPool.stake{value: 5 ether}();

        // 总共有 10 ETH 在借贷市场
        // 添加 1 ETH 利息（使总资产增加 10%）
        vm.prank(deployer);
        lendingPool.addInterest{value: 1 ether}();

        // Alice 和 Bob 各提取 5 ETH 本金
        uint256 aliceEthBefore = alice.balance;
        vm.prank(alice);
        stakingPool.withdraw(5 ether);
        uint256 aliceReceived = alice.balance - aliceEthBefore;

        uint256 bobEthBefore = bob.balance;
        vm.prank(bob);
        stakingPool.withdraw(5 ether);
        uint256 bobReceived = bob.balance - bobEthBefore;

        // 两人收到的 ETH 应该大致相同（各分到约 0.5 ETH 利息）
        assertApproxEqAbs(aliceReceived, bobReceived, 0.01 ether, "interest should be equally shared");
    }

    // ============================================================
    // 测试 8: 边界条件
    // ============================================================

    function test_NoRewardsWhenNoStakers() public {
        // 前进 10 个区块（没有任何人质押）
        vm.roll(block.number + 10);

        // Alice 现在质押
        vm.prank(alice);
        stakingPool.stake{value: 1 ether}();

        // 前进 1 个区块
        vm.roll(block.number + 1);

        // Alice 领取 — 应该只拿到 1 个区块的奖励（10 KK）
        // 而不是 11 个区块的（因为前 10 个区块没人质押）
        vm.prank(alice);
        stakingPool.claim();

        // 只拿到 1 × 10 = 10 KK（而不是 11 × 10 = 110 KK）
        assertEq(kkToken.balanceOf(alice), 10 ether, "only 1 block reward for when stakers exist");
    }

    function test_ManyBlocks_NoOverflow() public {
        vm.prank(alice);
        stakingPool.stake{value: 1 ether}();

        // 前进大量区块（模拟长时间运行）
        vm.roll(block.number + 10000);

        vm.prank(alice);
        stakingPool.claim();

        // 10000 × 10 KK = 100000 KK
        assertEq(kkToken.balanceOf(alice), 100000 ether, "100k KK after 10000 blocks");
    }

    function test_RewardCalculation_SingleBlockGranularity() public {
        // Alice 存 1 ETH
        vm.prank(alice);
        stakingPool.stake{value: 1 ether}();

        // Bob 存 9 ETH（总 10 ETH）
        vm.prank(bob);
        stakingPool.stake{value: 9 ether}();

        // 恰好 1 个区块后
        vm.roll(block.number + 1);

        // Alice 领取：1/10 × 10 = 1 KK
        vm.prank(alice);
        stakingPool.claim();
        assertEq(kkToken.balanceOf(alice), 1 ether);

        // Bob 领取：9/10 × 10 = 9 KK
        vm.prank(bob);
        stakingPool.claim();
        assertEq(kkToken.balanceOf(bob), 9 ether);
    }

    function test_Receive_Reverts() public {
        // 不能直接向 StakingPool 发送 ETH
        (bool ok, ) = address(stakingPool).call{value: 1 ether}("");
        assertFalse(ok, "direct ETH transfer should fail");
    }

    function test_Stake_DoesNotLoseRewardsOnSecondStake() public {
        // Alice 质押
        vm.prank(alice);
        stakingPool.stake{value: 10 ether}();

        // 前进 5 个区块
        vm.roll(block.number + 5);

        // Alice 再次质押（应该先自动结算之前的奖励）
        uint256 kkBefore = kkToken.balanceOf(alice);
        vm.prank(alice);
        stakingPool.stake{value: 5 ether}();
        uint256 kkAfter = kkToken.balanceOf(alice);

        // 应收到 5 个区块的奖励 = 50 KK
        assertEq(kkAfter - kkBefore, 50 ether);

        // 再前进 3 个区块并领取
        vm.roll(block.number + 3);
        vm.prank(alice);
        stakingPool.claim();

        // 总共应该拿到 (5 + 3) × 10 = 80 KK
        assertEq(kkToken.balanceOf(alice), 80 ether);
    }
}
