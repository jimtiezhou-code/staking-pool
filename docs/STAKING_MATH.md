# 质押挖矿计算逻辑原理详解

> 本文档深入剖析 StakingPool 合约的数学原理和计算推导过程。

---

## 目录

1. [问题定义](#1-问题定义)
2. [单位累计奖励算法](#2-单位累计奖励算法)
3. [数学推导](#3-数学推导)
4. [完整计算流程](#4-完整计算流程)
5. [多用户场景演练](#5-多用户场景演练)
6. [精度与边界处理](#6-精度与边界处理)
7. [借贷市场利息计算](#7-借贷市场利息计算)
8. [与经典实现的对比](#8-与经典实现的对比)

---

## 1. 问题定义

### 1.1 需求描述

一个质押挖矿系统，需要满足以下条件：

- **奖励来源**：每个区块产出固定数量 `R = 10 KK Token`
- **分配规则**：按用户的**质押金额**和**质押时长**公平分配
- **Gas 约束**：不能随着用户数量增长而线性增长

### 1.2 朴素方案的缺陷

**方案 A：每个区块遍历所有用户更新余额**

```solidity
// ❌ 不现实 — Gas 消耗 = O(用户数)
function distributeAllRewards() external {
    for (uint i = 0; i < allUsers.length; i++) {
        uint reward = allUsers[i].amount * REWARD_PER_BLOCK / totalStaked;
        allUsers[i].balance += reward;
    }
}
```

问题：用户数达到 1000 时，Gas 消耗已超过区块限制。必须有人主动调用，且调用者承担全部 Gas。

**方案 B：用户领取时回溯计算**

```solidity
// ❌ 需要记录每个用户每次操作的区块号
// 实现复杂，且多次小额质押时计算量大
```

### 1.3 正确方案：单位累计奖励

核心思想：**将每个区块的"每单位质押量的奖励"累加到一个全局变量中**，用户只需用自己质押量 × 全局累计值 - 已结算债务 = 待领奖励。

```
时间复杂度：O(1)（每次用户操作）
空间复杂度：O(用户数)（不可避免）
```

---

## 2. 单位累计奖励算法

### 2.1 数据结构

```solidity
// ===== 全局状态 =====
uint256 accRewardPerShare;   // 每单位质押量的累计奖励（× 1e18）
uint256 totalStaked;          // 总质押量
uint256 lastBlock;            // 上次更新时的区块号

// ===== 用户状态 =====
struct UserInfo {
    uint256 amount;            // 用户质押量
    uint256 rewardDebt;        // 已结算奖励债务
    uint256 lpShares;          // 借贷市场份额（与奖励计算无关）
}
```

### 2.2 核心公式

#### 更新全局状态

```
blocksElapsed = currentBlock - lastBlock
newRewards = blocksElapsed × REWARD_PER_BLOCK

if totalStaked > 0:
    accRewardPerShare += newRewards × PRECISION / totalStaked

lastBlock = currentBlock
```

#### 计算用户待领奖励

```
pending = user.amount × accRewardPerShare / PRECISION - user.rewardDebt
```

#### 用户操作后更新 rewardDebt

```
user.rewardDebt = user.amount × accRewardPerShare / PRECISION
```

### 2.3 关键洞察

| 变量 | 含义 | 类比 |
|------|------|------|
| `accRewardPerShare` | 从创世到现在的每单位质押量奖励 | 公司股价 |
| `user.amount` | 用户持有的"份额" | 持股数量 |
| `user.rewardDebt` | 用户已经"行权"过的奖励 | 已领取的分红 |
| `pending` | 当前待领奖励 | 未领分红 |

**类比理解**：
- `accRewardPerShare` 就像公司累计的"每股分红"
- 每次分红（新区块）时，每股分红会增加
- 用户应得 = 持股数量 × 当前每股分红 - 已领取的分红

---

## 3. 数学推导

### 3.1 前提

设：
- $R = 10$（每个区块的奖励，单位 KK Token）
- $S_t$：区块 $t$ 时的总质押量
- $A_u$：用户 $u$ 的质押量（假设在该时间段内不变）

### 3.2 每个区块的每单位奖励

在区块 $t$，如果总质押量为 $S_t > 0$：

$$r_t = \frac{R}{S_t}$$

其中 $r_t$ 是"每个单位质押量在区块 $t$ 获得的奖励"。

### 3.3 累计每单位奖励

从区块 $T_0$ 到区块 $T_1$，累计每单位奖励为：

$$\text{accRPS} = \sum_{t=T_0}^{T_1-1} \frac{R}{S_t}$$

代码实现（处理 $S_t$ 不变的情况）：

```solidity
// _updatePool()
uint256 blocksElapsed = currentBlock - lastBlock;
uint256 newRewards = blocksElapsed * REWARD_PER_BLOCK;
accRewardPerShare += (newRewards * PRECISION) / totalStaked;
```

**精度处理**：
- Solidity 整数除法会截断小数部分
- 乘以 `PRECISION = 1e18` 保留 18 位小数精度
- 实际存储的 `accRewardPerShare` 已放大 $10^{18}$ 倍

### 3.4 用户的总应得奖励

如果在时间段内 $A_u$ 不变，用户 $u$ 应得的奖励为：

$$\text{totalReward}_u = \sum_{t=T_0}^{T_1-1} A_u \times \frac{R}{S_t} = A_u \times \sum_{t=T_0}^{T_1-1} \frac{R}{S_t} = A_u \times \text{accRPS}$$

代码中需要除以 PRECISION：

```solidity
totalEarned = user.amount * accRewardPerShare / PRECISION
```

### 3.5 已结算债务

设用户 $u$ 上次结算时的累计奖励为 $\text{accRPS}_{last}$，则：

$$\text{rewardDebt}_u = A_u \times \text{accRPS}_{last}$$

### 3.6 待领奖励

$$\text{pending}_u = A_u \times \text{accRPS}_{current} - A_u \times \text{accRPS}_{last}$$

$$= A_u \times (\text{accRPS}_{current} - \text{accRPS}_{last})$$

$$= \frac{A_u \times \text{accRewardPerShare}}{PRECISION} - \text{rewardDebt}$$

---

## 4. 完整计算流程

### 4.1 stake() 质押流程

```
输入: msg.value (质押的 ETH 数量)

1. _updatePool()
   → 将全局奖励累积到最新区块

2. if user.amount > 0:
       pending = (user.amount × accRewardPerShare / PRECISION) - user.rewardDebt
       mint(pending KK Token to user)  // 先结算旧奖励

3. lendingPool.deposit{value: msg.value}()
   → 将 ETH 存入借贷市场，获得 lpShares

4. user.amount += msg.value
   user.lpShares += newShares
   user.rewardDebt = user.amount × accRewardPerShare / PRECISION  // 重置债务
   
5. totalStaked += msg.value
```

**关键点**：步骤 2 在步骤 4 之前执行，确保用户不会因为操作顺序而损失奖励。

### 4.2 claim() 领取流程

```
1. _updatePool()

2. pending = (user.amount × accRewardPerShare / PRECISION) - user.rewardDebt

3. if pending == 0: revert

4. user.rewardDebt = user.amount × accRewardPerShare / PRECISION

5. mint(pending KK Token to user)
```

**关键点**：步骤 4 在步骤 5 之前执行（Checks-Effects-Interactions 模式），防止重入攻击。

### 4.3 withdraw() 提现流程

```
输入: amount (要提取的质押量)

1. _updatePool()

2. if user.amount > 0:
       pending = calculate + mint  // 同 stake()

3. lpSharesToBurn = amount × user.lpShares / user.amount
   ethReceived = lendingPool.withdraw(lpSharesToBurn)

4. user.amount -= amount
   user.lpShares -= lpSharesToBurn
   user.rewardDebt = user.amount × accRewardPerShare / PRECISION

5. totalStaked -= amount

6. send(ethReceived to user)
```

**利息计算**：
```
interest = ethReceived - amount
```
利息来自借贷市场的 share price 增长，不参与 KK Token 分配。

### 4.4 _pendingReward() 查询流程

```
1. acc = accRewardPerShare (当前存储值)

2. if currentBlock > lastBlock AND totalStaked > 0:
       blocksElapsed = currentBlock - lastBlock
       newRewards = blocksElapsed × REWARD_PER_BLOCK
       acc += (newRewards × PRECISION) / totalStaked
       //      ↑ 模拟 _updatePool() 但不修改状态

3. return (user.amount × acc / PRECISION) - user.rewardDebt
```

**为什么 _pendingReward 可以"模拟"而不实际执行 _updatePool？**

因为 _pendingReward 只需要知道"如果现在更新，accRewardPerShare 会是多少"，不需要真的写入存储。这是 View 函数的关键优化。

---

## 5. 多用户场景演练

### 5.1 场景设定

- 区块 100：Alice 质押 10 ETH
- 区块 105：Bob 质押 30 ETH
- 区块 110：Alice 和 Bob 领取奖励

### 5.2 逐步计算

#### 区块 100：Alice stake 10 ETH

```
_updatePool(): lastBlock = 100, blocksElapsed = 0, 无操作
userInfo[Alice]: amount = 10, rewardDebt = 0
totalStaked = 10
```

#### 区块 101~104：Alice 独占

每个区块产出 10 KK，Alice 独占（100%份额）。

```
_block 101~104 (4 个区块): 无用户操作，accRewardPerShare 不更新
但 Alice 的 pending 在查询时会计算
```

实际上，`accRewardPerShare` 只在用户操作时更新。所以区块 101~104 期间没有任何更新。

#### 区块 105：Bob stake 30 ETH

```
_updatePool():
  blocksElapsed = 105 - 100 = 5
  newRewards = 5 × 10 = 50 KK
  accRewardPerShare = 0 + (50 × 1e18 / 10) = 5e18

Alice pending = (10 × 5e18 / 1e18) - 0 = 50 KK  ← 先结算
Alice.rewardDebt = 10 × 5e18 / 1e18 = 50

Bob 存入:
  userInfo[Bob]: amount = 30, rewardDebt = 30 × 5e18 / 1e18 = 150
  totalStaked = 40
```

#### 区块 106~109：Alice + Bob 共享

```
无用户操作，accRewardPerShare 保持 5e18
```

#### 区块 110：Alice 领取

```
_updatePool():
  blocksElapsed = 110 - 105 = 5
  newRewards = 5 × 10 = 50 KK
  accRewardPerShare = 5e18 + (50 × 1e18 / 40) = 5e18 + 1.25e18 = 6.25e18

Alice:
  pending = (10 × 6.25e18 / 1e18) - 50 = 62.5 - 50 = 12.5 KK
  rewardDebt = 10 × 6.25e18 / 1e18 = 62.5
  累计领取 = 50 + 12.5 = 62.5 KK
```

#### 区块 110：Bob 领取

```
_updatePool(): 同一区块已更新过，blocksElapsed = 0，跳过

Bob:
  pending = (30 × 6.25e18 / 1e18) - 150 = 187.5 - 150 = 37.5 KK
  累计领取 = 37.5 KK
```

### 5.3 验证

```
Alice: 62.5 KK
  - 前 5 区块独占: 10/10 × 50 = 50 KK ✓
  - 后 5 区块共享: 10/40 × 50 = 12.5 KK ✓
  - 总计: 62.5 KK ✓

Bob: 37.5 KK
  - 后 5 区块共享: 30/40 × 50 = 37.5 KK ✓

总产出: 62.5 + 37.5 = 100 KK = 10 blocks × 10 KK/block ✓
```

### 5.4 账目核对

| 区块 | Alice 份额 | Bob 份额 | Alice 累计 | Bob 累计 |
|------|-----------|----------|-----------|----------|
| 100 | 100% | - | 0 | - |
| 101-104 | 100% | - | 40 KK | - |
| 105 | 25% | 75% | 42.5 KK | 7.5 KK |
| 106-109 | 25% | 75% | 52.5 KK | 37.5 KK |
| 110 | 25% | 75% | 55 KK | 45 KK |

**总共 100 KK 全部分配完毕** ✅

---

## 6. 精度与边界处理

### 6.1 PRECISION 因子的选择

```solidity
uint256 public constant PRECISION = 1e18;
```

| PRECISION | 优点 | 缺点 |
|-----------|------|------|
| 1e18 | 精度高，与 ETH 小数位一致 | 极端情况可能溢出 |
| 1e12 | 兼容性好（MasterChef 使用） | 精度略低 |

**溢出风险分析**：
- `accRewardPerShare` 最大 = `blocksElapsed × REWARD_PER_BLOCK × PRECISION / totalStaked`
- 假设 1 亿区块 × 10 KK × 1e18 / 1 wei = 10^9 × 10^19 × 10^18 = 10^46
- uint256 最大 = 2^256 ≈ 10^77
- 足够安全 ✅

### 6.2 除零保护

```solidity
if (totalStaked > 0) {
    accRewardPerShare += (newRewards * PRECISION) / totalStaked;
}
```

当 `totalStaked == 0` 时，跳过奖励分配。这些区块的 10 KK 奖励**永久丢失**。

**设计考量**：这是合理的选择，因为在没人质押时发放奖励没有受益者，且奖励代币尚未铸造（不会永久锁在合约里）。

### 6.3 同一区块不重复更新

```solidity
if (currentBlock <= lastBlock) {
    return; // 同一区块内不重复更新
}
```

防止同一区块内多次操作导致重复计算奖励。

### 6.4 小数截断

每个区块的计算中，`(newRewards * PRECISION) / totalStaked` 会有整数除法的截断误差。

**误差量级**：
- 在最坏情况下，每区块截断 < 1 wei（PRECISION 单位）
- 即每区块损失 < 10^-18 KK × totalStaked
- 对于 10 ETH 的池子，每区块误差 < 10^-11 KK，可忽略不计

### 6.5 用户操作时的精度保持

```solidity
// stake 时
if (user.amount > 0) {
    uint256 pending = _pendingReward(msg.sender);
    if (pending > 0) {
        _safeMintKK(msg.sender, pending);  // mint 完整的 pending
    }
}
// 始终先结算旧奖励，再更新 amount 和 rewardDebt
user.amount += msg.value;
user.rewardDebt = (user.amount * accRewardPerShare) / PRECISION;
```

确保用户不会因为更新顺序损失任何已累积的奖励。

---

## 7. 借贷市场利息计算

### 7.1 Share Price 模型

```solidity
// MockLendingPool 中的 share price 计算
if (totalShares == 0) {
    sharePrice = 1 ether;  // 初始 1:1
} else {
    sharePrice = totalAssets * 1e18 / totalShares;
}
```

### 7.2 利息累积

利息通过直接向借贷市场转入 ETH 来模拟：

```solidity
function addInterest() external payable {
    totalAssets += msg.value;  // 增加总资产但不增加份额
    // → share price 上升 → 所有存款人受益
}
```

### 7.3 用户提取时的利息计算

```solidity
// StakingPool.withdraw()
uint256 lpSharesToBurn = (amount * user.lpShares) / user.amount;
uint256 ethBefore = address(this).balance;
lendingPool.withdraw(lpSharesToBurn);
uint256 ethReceived = address(this).balance - ethBefore;

// ethReceived = amount + interest
uint256 interest = ethReceived > amount ? ethReceived - amount : 0;
```

### 7.4 利息对 KK 奖励的影响

**利息不影响 KK Token 的分配**。KK 奖励仅基于 `user.amount`（原始质押金额），而非借贷市场中的实际余额。

```
KK 奖励 ∝ user.amount (原始质押量)
利息收益 ∝ user 在借贷市场中的份额
```

这是一个重要的设计选择：即使借贷市场产生了大量利息，用户的 KK 挖矿奖励也不会因此增加或减少。

---

## 8. 与经典实现的对比

### 8.1 对比表

| 特性 | 本项目 StakingPool | Synthetix StakingRewards | SushiSwap MasterChef |
|------|-------------------|--------------------------|---------------------|
| **精度因子** | `1e18` | `1e18` | `1e12` |
| **奖励来源** | 每区块固定 | 预先存入合约 | 每区块固定（农场） |
| **多代币奖励** | 单一 KK Token | 单一 SNX/其他 | 支持多个池子 |
| **借贷集成** | ✅ 内置 | ❌ | ❌ |
| **紧急提现** | ✅ | ❌ | ✅ |
| **质押代币** | ETH（原生） | ERC20 LP Token | ERC20 LP Token |

### 8.2 MasterChef 的做法

SushiSwap 的 MasterChef 使用了同样的单位累计模式，但精度因子为 `1e12`：

```solidity
// MasterChef V1
pool.accSushiPerShare += (sushiReward * 1e12) / pool.lpSupply;
```

使用 `1e12` 而非 `1e18` 的原因：
- Sushi Token 精度为 18 位
- `accSushiPerShare` 需要同时容纳"整数部分"和"小数部分"
- 如果不放大，整数除法会丢失所有小数
- `1e12` 在保持足够精度的同时，比 `1e18` 更节省范围空间

### 8.3 本项目的选择

使用 `1e18` 的原因：
- KK Token 也是 18 位精度
- 与用户质押量精度的基数一致，简化计算
- 在 Foundry/现代 Solidity 环境下无需担心溢出（uint256 范围足够大）

---

## 附录 A：代码中的关键公式速查

| 公式 | 代码位置 | 说明 |
|------|----------|------|
| `accRewardPerShare += blocksElapsed × 10e18 × 1e18 / totalStaked` | `StakingPool._updatePool()` | 更新全局累计 |
| `pending = amount × acc / 1e18 - rewardDebt` | `StakingPool._pendingReward()` | 计算待领 |
| `rewardDebt = amount × accRewardPerShare / 1e18` | `stake/claim/withdraw` | 重置债务 |
| `lpSharesToBurn = withdrawAmount × lpShares / amount` | `StakingPool.withdraw()` | 计算要销毁的份额 |
| `shares = assets × totalShares / totalAssets` | `MockLendingPool.deposit()` | 借贷市场存入 |
| `amount = shares × totalAssets / totalShares` | `MockLendingPool.withdraw()` | 借贷市场提取 |

## 附录 B：常见问题

**Q1: 如果用户在两个区块之间 stake 和 claim，会漏掉奖励吗？**

不会。每次用户操作时都会调用 `_updatePool()`，确保 `accRewardPerShare` 是最新的。

**Q2: 为什么 rewardDebt 不是直接用累计领取量？**

因为用户质押量会变化。如果用累计领取量，当用户增加质押时，无法正确计算新增部分对应的"已结算基准"。

**Q3: 借贷市场的利息什么时候体现在用户余额中？**

只有当用户调用 `withdraw()` 时才能收到利息。`pendingReward()` 只查询 KK Token 奖励，不包含借贷利息。

**Q4: totalStaked == 0 期间的区块奖励去哪了？**

永久丢失。这些 KK Token 从未被铸造（因为只有在 claim/stake/withdraw 时才会 mint）。

**Q5: 为什么不把奖励自动复投（compound）？**

自动复投需要额外设计，会增加 gas 成本和合约复杂度。用户可以手动实现：claim → stake。
