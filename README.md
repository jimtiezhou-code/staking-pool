# StakingPool — 质押挖矿合约（单位累计奖励模式）

> 用户质押 ETH 赚取 KK Token，同时质押的 ETH 存入借贷市场赚取利息。

---

## 📋 项目概述

本项目实现了一个完整的质押挖矿系统，核心采用 DeFi 中经典的**单位累计奖励（Accumulated Reward Per Share）**模式。

### 核心功能

| 功能 | 说明 |
|------|------|
| 💰 **质押** | 用户随时可以质押 ETH |
| 🎁 **挖矿奖励** | 每个区块产出 10 KK Token，按质押量和时长公平分配 |
| 💸 **领取奖励** | 随时领取 KK Token 奖励 |
| 🏦 **借贷集成** | 质押的 ETH 存入借贷市场赚取额外利息 |

### 合约架构

```
┌──────────────────────────────────────────────┐
│                  StakingPool                  │
│  ┌────────────┐  ┌────────────────────────┐  │
│  │  质押 ETH   │→│   存入 MockLendingPool   │  │
│  │  stake()   │  │   deposit() → 赚利息    │  │
│  └────────────┘  └────────────────────────┘  │
│  ┌────────────┐  ┌────────────────────────┐  │
│  │  挖矿奖励   │←│   每个区块产出 10 KK     │  │
│  │  claim()   │  │   按质押比例分配         │  │
│  └────────────┘  └────────────────────────┘  │
│  ┌────────────┐                              │
│  │  提取质押   │  从借贷市场取回 ETH + 利息   │
│  │  withdraw() │                              │
│  └────────────┘                              │
└──────────────────────────────────────────────┘
```

---

## 🔬 核心算法：单位累计奖励（Accumulated Reward Per Share）

### 问题背景

这是 DeFi 质押挖矿中最核心的计算模式，由 **Synthetix StakingRewards** 和 **SushiSwap MasterChef** 推广使用。

**核心问题**：如何公平地按质押金额和质押时长分配每个区块的奖励？

**朴素方案的问题**：如果每次用户操作时遍历所有用户更新余额 → Gas 消耗随用户数线性增长，不可行。

**正确方案**：维护全局的"单位份额累计奖励"，每个用户只需用自己当前质押量 × 单位累计奖励 - 已结算的债务，即可算出待领奖励。

### 数学推导

#### 第一步：定义单位奖励

每个区块产出 $R = 10$ KK Token，总质押量为 $S$：

$$rewardPerShare = \frac{R}{S}$$

#### 第二步：累积单位奖励

定义全局变量 `accRewardPerShare`，记录从创世到当前区块每单位质押量的累计奖励：

$$accRewardPerShare = \sum \frac{R_i}{S_i}$$

代码实现：
```solidity
accRewardPerShare += (blocksElapsed * REWARD_PER_BLOCK * PRECISION) / totalStaked;
```

#### 第三步：用户待领奖励

用户 $u$ 的待领奖励 = 总应得 - 已结算：

$$pending_u = \frac{A_u \times accRewardPerShare}{PRECISION} - rewardDebt_u$$

其中：
- $A_u$ = 用户质押量
- $rewardDebt_u$ = 用户上次操作时记录的 $A_u \times accRewardPerShare / PRECISION$

#### 第四步：用户操作时更新

**质押 / 领取 / 提现**时：
1. 先计算 `pending` 并发放
2. 更新 `user.amount`
3. 更新 `rewardDebt = user.amount × accRewardPerShare / PRECISION`

### 图解

```
时间线：
───────────────────────────────────────────────────────►

区块 #100: Alice 质押 10 ETH
  → totalStaked = 10
  → Alice.amount = 10, Alice.rewardDebt = 0

区块 #101~#105: 5 个区块，产出 50 KK
  → accRewardPerShare = 50 * 1e18 / 10 = 5e18

区块 #105: Bob 质押 30 ETH
  → totalStaked = 40
  → Alice 领取 50 KK（自动结算）
  → Bob.amount = 30, Bob.rewardDebt = 30 * 5e18 / 1e18 = 150

区块 #106~#110: 5 个区块，产出 50 KK
  → accRewardPerShare += 50 * 1e18 / 40 = 1.25e18
  → accRewardPerShare = 6.25e18

区块 #110: Alice 领取
  → pending = 10 * 6.25e18 / 1e18 - 50 = 62.5 - 50 = 12.5 KK
  → Alice 总计 = 50 + 12.5 = 62.5 KK ✅

区块 #110: Bob 领取
  → pending = 30 * 6.25e18 / 1e18 - 150 = 187.5 - 150 = 37.5 KK
  → Bob 总计 = 37.5 KK ✅

验证：总产出 100 KK = 62.5 (Alice) + 37.5 (Bob) ✅
```

---

## 🏦 借贷市场集成

### 设计思路

用户质押的 ETH 不会闲置在 StakingPool 中，而是存入借贷市场赚取额外利息。

### 接口抽象

通过 `ILendingPool` 接口解耦，可以对接任意借贷协议：

```solidity
interface ILendingPool {
    function deposit(address user) external payable returns (uint256 shares);
    function withdraw(uint256 shares) external returns (uint256 amount);
    function balanceOf(address user) external view returns (uint256);
    function sharesOf(address user) external view returns (uint256);
}
```

### 利息模型

| 步骤 | 操作 | 说明 |
|------|------|------|
| 存入 | `lendingPool.deposit{value: x}(address(this))` | ETH → lpShares（按当时 share price） |
| 利息累积 | 借贷市场收到借款人利息 | share price 升值 |
| 提取 | `lendingPool.withdraw(lpShares)` | lpShares → ETH（含利息） |
| 利息 = 提取的 ETH - 原始质押 | | |

### 对接真实协议

修改 `ILendingPool` 实现即可：

| 协议 | 存入方法 | 提取方法 |
|------|----------|----------|
| **Aave V3** | `pool.supply{value: x}(WETH, x, address(this), 0)` | `pool.withdraw(WETH, x, address(this))` |
| **Compound V3** | `comet.supply{value: x}(WETH, x)` | `comet.withdraw(WETH, x)` |
| **Lido** | `Lido.submit{value: x}(referral)` → stETH | `stETH.transfer(...)` 或在 Curve 兑换 |

### 利息分配

利息按每个用户在借贷市场中的份额比例自动分配。

- 用户 A 存入 5 ETH（50% 份额）
- 用户 B 存入 5 ETH（50% 份额）
- 借贷市场产生 1 ETH 利息

→ 用户 A 提取时获得约 5.5 ETH，用户 B 同样约 5.5 ETH。

---

## 🚀 快速开始

### 前置条件

```bash
# 安装 Foundry
curl -L https://foundry.paradigm.xyz | bash
foundryup
```

### 编译

```bash
cd staking-pool
forge build
```

### 测试

```bash
forge test -vvv
```

```
✅ 24 tests passed, 0 failed
```

### 本地部署

```bash
# Terminal 1: 启动 Anvil 本地链
anvil --port 8545

# Terminal 2: 部署合约
forge script script/Deploy.s.sol --rpc-url http://localhost:8545 --broadcast

# 或手动部署
PRIVATE_KEY="0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"

forge create --rpc-url http://localhost:8545 --private-key $PRIVATE_KEY --broadcast src/KKToken.sol:KKToken
forge create --rpc-url http://localhost:8545 --private-key $PRIVATE_KEY --broadcast src/MockLendingPool.sol:MockLendingPool
forge create --rpc-url http://localhost:8545 --private-key $PRIVATE_KEY --broadcast src/StakingPool.sol:StakingPool --constructor-args <KKToken> <LendingPool>
```

### 交互示例

```bash
STAKING_POOL="<部署地址>"
USER_KEY="0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"
USER_ADDR="0x70997970C51812dc3A010C7d01b50e0d17dc79C8"

# 质押 1 ETH
cast send --rpc-url http://localhost:8545 --private-key $USER_KEY \
  $STAKING_POOL "stake()" --value 1ether

# 等待几个区块...

# 查看待领奖励
cast call --rpc-url http://localhost:8545 \
  $STAKING_POOL "pendingReward(address)(uint256)" $USER_ADDR

# 领取 KK Token 奖励
cast send --rpc-url http://localhost:8545 --private-key $USER_KEY \
  $STAKING_POOL "claim()"

# 提取质押（含利息）
cast send --rpc-url http://localhost:8545 --private-key $USER_KEY \
  $STAKING_POOL "withdraw(uint256)" 1000000000000000000
```

---

## 📊 测试覆盖

| 分类 | 测试 | 说明 |
|------|------|------|
| **部署** | `test_Deployment_InitialState` | 初始状态验证 |
| | `test_Deployment_KKTokenOwnerIsStakingPool` | 权限转移验证 |
| **质押** | `test_Stake_SingleUser` | 单人质押 |
| | `test_Stake_ZeroAmount_Reverts` | 零质押拒绝 |
| | `test_Stake_MultipleUsers` | 多用户质押 |
| | `test_Stake_IncrementsLpShares` | 重复质押份额累加 |
| **领取** | `test_Claim_RewardsAfterBlocks` | 基本奖励领取 |
| | `test_Claim_NoRewardsWhenNoStake` | 无质押无法领取 |
| | `test_Claim_MultipleClaims` | 多次领取 |
| | `test_Claim_UpdatedOnStake` | 质押时自动结算奖励 |
| **公平分配** | `test_FairDistribution_TwoUsers_DifferentStakes` | 不同质押量按比例分配 |
| | `test_FairDistribution_StakeAtDifferentTimes` | 不同时间加入的正确分配 |
| | `test_RewardCalculation_SingleBlockGranularity` | 单区块粒度精度验证 |
| **提现** | `test_Withdraw_Full` | 全额提取（含奖励） |
| | `test_Withdraw_Partial` | 部分提取 |
| | `test_Withdraw_Insufficient_Reverts` | 超额提取拒绝 |
| | `test_EmergencyWithdraw` | 紧急提现（不领奖励） |
| **借贷** | `test_LendingInterest_AccruesAndWithdrawn` | 利息累积验证 |
| | `test_LendingInterest_SharedAmongAllStakers` | 利息公平分配 |
| **边界** | `test_NoRewardsWhenNoStakers` | 无质押时跳过奖励 |
| | `test_ManyBlocks_NoOverflow` | 10000 区块无溢出 |
| | `test_Receive_Reverts` | 拒绝直接 ETH 转账 |

---

## 📁 项目结构

```
staking-pool/
├── foundry.toml                       # Foundry 配置
├── README.md                          # 项目文档
├── script/
│   └── Deploy.s.sol                   # 部署脚本
├── src/
│   ├── interfaces/
│   │   └── ILendingPool.sol           # 借贷市场接口
│   ├── KKToken.sol                    # KK 奖励代币（ERC20）
│   ├── MockLendingPool.sol            # 模拟借贷市场
│   └── StakingPool.sol               # 质押池主合约 ⭐
└── test/
    └── StakingPool.t.sol              # 完整测试套件（24 个测试）
```

---

## 🔑 关键代码片段

### 更新全局奖励状态

```solidity
function _updatePool() private {
    uint256 currentBlock = block.number;
    if (currentBlock <= lastBlock) return;

    uint256 blocksElapsed = currentBlock - lastBlock;

    if (totalStaked > 0) {
        uint256 newRewards = blocksElapsed * REWARD_PER_BLOCK;
        // 核心：将新奖励除以总质押量，累积到单位份额奖励
        accRewardPerShare += (newRewards * PRECISION) / totalStaked;
    }

    lastBlock = currentBlock;
}
```

### 计算用户待领奖励

```solidity
function _pendingReward(address _user) private view returns (uint256) {
    UserInfo storage user = userInfo[_user];
    if (user.amount == 0) return 0;

    // 先计算如果现在 update，accRewardPerShare 是多少
    uint256 acc = accRewardPerShare;
    uint256 currentBlock = block.number;
    if (currentBlock > lastBlock && totalStaked > 0) {
        uint256 blocksElapsed = currentBlock - lastBlock;
        uint256 newRewards = blocksElapsed * REWARD_PER_BLOCK;
        acc += (newRewards * PRECISION) / totalStaked;
    }

    // pending = 应得总额 - 已结算债务
    return (user.amount * acc) / PRECISION - user.rewardDebt;
}
```

---

## ⚠️ 注意事项

1. **PRECISION 精度**：使用 `1e18` 作为精度因子，在极端情况下（stake 很小、区块很多）可能有精度损失
2. **无质押期间**：如果 `totalStaked == 0`，这些区块的奖励永久丢失
3. **借贷风险**：真实借贷协议存在智能合约风险和清算风险
4. **Gas 优化**：每次用户操作前需要 `_updatePool()`，频繁操作会增加 gas 成本
5. **利息延迟**：借贷市场的利息不会实时反映在用户余额中，只有提现时才体现

---

## 📚 参考资源

- [Synthetix StakingRewards](https://github.com/Synthetixio/synthetix/blob/develop/contracts/StakingRewards.sol)
- [SushiSwap MasterChef](https://github.com/sushiswap/sushiswap/blob/master/contracts/MasterChef.sol)
- [Aave V3 Documentation](https://docs.aave.com/developers/)
- [EIP-4626 Tokenized Vault Standard](https://eips.ethereum.org/EIPS/eip-4626)
