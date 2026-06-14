// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {KKToken} from "./KKToken.sol";
import {ILendingPool} from "./interfaces/ILendingPool.sol";

/**
 * @title StakingPool — 质押挖矿合约
 * @notice 用户质押 ETH 赚取 KK Token，质押的 ETH 同时存入借贷市场赚取利息。
 *
 * ============================================================
 * 核心机制：单位累计奖励（Accumulated Reward Per Share）
 * ============================================================
 *
 * 这是 DeFi 质押挖矿中最核心的计算模式，由 Synthetix 的 StakingRewards
 * 和 SushiSwap 的 MasterChef 推广使用。
 *
 * 问题：如何公平地按质押金额和质押时长分配奖励？
 *
 * 方案：维护一个全局的"单位份额累计奖励"（accRewardPerShare），
 *       记录从创世到现在的每单位质押量累积的奖励。
 *
 *       用户应得奖励 = 用户质押量 × accRewardPerShare - 用户已领取的"债务"
 *       pending = user.amount * accRewardPerShare / PRECISION - user.rewardDebt
 *
 * 详细推导：
 *
 * 第 1 步：每个区块产出固定奖励
 *   rewardPerBlock = 10 KK
 *
 * 第 2 步：每区块的单位份额奖励
 *   rewardPerShare = rewardPerBlock / totalStaked
 *   （当 totalStaked > 0 时）
 *
 * 第 3 步：累积单位份额奖励
 *   accRewardPerShare += rewardPerShare
 *   实际上：
 *   accRewardPerShare += (blocksElapsed * rewardPerBlock * PRECISION) / totalStaked
 *
 * 第 4 步：用户待领奖励
 *   pending = (user.amount * accRewardPerShare / PRECISION) - user.rewardDebt
 *
 * 第 5 步：用户 stake/withdraw/claim 时更新 rewardDebt
 *   user.rewardDebt = user.amount * accRewardPerShare / PRECISION
 *
 * 为什么 rewardDebt 这样定义？
 * - rewardDebt 记录用户已经"结算"过的 accRewardPerShare 对应的奖励
 * - 后续新产生的奖励 = 当前应得 - 已结算 = pending
 * - 每次用户操作时，先结算 pending 奖励，再更新 rewardDebt
 *
 * ============================================================
 * 借贷市场集成
 * ============================================================
 *
 * 用户质押的 ETH 不会闲置，而是存入 ILendingPool 赚取额外利息。
 * 利息以 ETH 形式累积，不会影响 KK Token 的分配。
 *
 * 利息计算：
 * - 存入时：ETH → lpShares（按当时 share price）
 * - 提取时：lpShares → ETH（按当前 share price，包含利息）
 * - 利息 = 提取的 ETH - 存入的 ETH
 *
 * 集成真实协议示例（修改 ILendingPool 实现即可）：
 * - Aave V3: 调用 pool.supply{value: x}(WETH, x, address(this), 0)
 * - Compound V3: 调用 comet.supply{value: x}(WETH, x)
 * - Lido: 调用 Lido.submit{value: x}(referral)
 *
 * ============================================================
 * 安全考虑
 * ============================================================
 * - ReentrancyGuard: 防止重入攻击
 * - 每次用户操作前先 updatePool(): 确保奖励数据是最新的
 * - 先结算 pending 再修改用户状态: 防止奖励丢失
 * - totalStaked == 0 时跳过分发: 防止除零错误
 */
contract StakingPool is ReentrancyGuard {
    // ============ 常量 ============

    /// @dev 每个区块产出的 KK Token 数量（10 KK）
    uint256 public constant REWARD_PER_BLOCK = 10 ether;

    /// @dev 精度因子，用于 accRewardPerShare 的小数部分
    ///      因为 Solidity 整数除法会截断，需要放大 1e18 倍保存精度
    uint256 public constant PRECISION = 1e18;

    // ============ 状态变量 ============

    /// @dev KK Token 合约
    KKToken public immutable kkToken;

    /// @dev 借贷市场合约
    ILendingPool public immutable lendingPool;

    /// @dev 累计单位份额奖励（乘以 PRECISION）
    ///      accRewardPerShare = Σ (每区块奖励 / totalStaked)
    uint256 public accRewardPerShare;

    /// @dev 上次更新奖励的区块号
    uint256 public lastBlock;

    /// @dev 总质押量（ETH，不含利息）
    uint256 public totalStaked;

    // ============ 用户信息 ============

    struct UserInfo {
        /// @dev 用户质押的 ETH 数量（原始质押金额，不含利息）
        uint256 amount;
        /// @dev 用户已结算的奖励债务
        ///      rewardDebt = amount * accRewardPerShare / PRECISION（在最近一次操作时）
        uint256 rewardDebt;
        /// @dev 用户在借贷市场中的份额数
        uint256 lpShares;
    }

    mapping(address => UserInfo) public userInfo;

    // ============ 事件 ============

    event Staked(address indexed user, uint256 amount, uint256 lpShares);
    event Withdrawn(address indexed user, uint256 amount, uint256 lpShares, uint256 interest);
    event RewardClaimed(address indexed user, uint256 amount);
    event PoolUpdated(uint256 blocksElapsed, uint256 newRewards, uint256 accRewardPerShare);

    // ============ 构造函数 ============

    /**
     * @param _kkToken KK Token 合约地址
     * @param _lendingPool 借贷市场合约地址
     */
    constructor(address _kkToken, address _lendingPool) {
        require(_kkToken != address(0), "StakingPool: zero KK token address");
        require(_lendingPool != address(0), "StakingPool: zero lending pool address");

        kkToken = KKToken(_kkToken);
        lendingPool = ILendingPool(_lendingPool);
        lastBlock = block.number;
    }

    // ============ 核心函数 ============

    /**
     * @dev 质押 ETH
     *      1. 更新全局奖励状态
     *      2. 结算并发送用户待领的 KK 奖励
     *      3. 将 ETH 存入借贷市场
     *      4. 更新用户质押记录
     *
     *      msg.value 就是要质押的 ETH 数量
     */
    function stake() external payable nonReentrant {
        require(msg.value > 0, "StakingPool: zero stake");

        UserInfo storage user = userInfo[msg.sender];

        // Step 1: 更新全局奖励（累积至今的区块奖励）
        _updatePool();

        // Step 2: 结算并发放待领的 KK 奖励
        if (user.amount > 0) {
            uint256 pending = _pendingReward(msg.sender);
            if (pending > 0) {
                _safeMintKK(msg.sender, pending);
            }
        }

        // Step 3: 将质押的 ETH 存入借贷市场
        //         记录存入前 lendingPool 给 StakingPool 的份额
        uint256 sharesBefore = lendingPool.sharesOf(address(this));
        lendingPool.deposit{value: msg.value}(address(this));
        uint256 sharesReceived = lendingPool.sharesOf(address(this)) - sharesBefore;

        // Step 4: 更新用户状态
        user.amount += msg.value;
        user.lpShares += sharesReceived;
        user.rewardDebt = (user.amount * accRewardPerShare) / PRECISION;

        totalStaked += msg.value;

        emit Staked(msg.sender, msg.value, sharesReceived);
    }

    /**
     * @dev 领取 KK Token 奖励
     *      1. 更新全局奖励状态
     *      2. 计算并发送待领奖励
     *      3. 更新用户的 rewardDebt
     */
    function claim() external nonReentrant {
        UserInfo storage user = userInfo[msg.sender];

        _updatePool();

        uint256 pending = _pendingReward(msg.sender);
        require(pending > 0, "StakingPool: no pending rewards");

        // 更新 rewardDebt（必须在发送奖励之前更新，防止重入）
        user.rewardDebt = (user.amount * accRewardPerShare) / PRECISION;

        _safeMintKK(msg.sender, pending);

        emit RewardClaimed(msg.sender, pending);
    }

    /**
     * @dev 提取质押的 ETH（含借贷市场利息）
     *      1. 更新全局奖励状态
     *      2. 结算并发送 KK 奖励
     *      3. 从借贷市场提取 ETH（含利息）
     *      4. 发送 ETH 给用户
     *
     * @param amount 要提取的质押金额（不含利息，单位为 wei）
     *               实际返回的 ETH = amount + 该部分对应的利息
     */
    function withdraw(uint256 amount) external nonReentrant {
        require(amount > 0, "StakingPool: zero withdraw");

        UserInfo storage user = userInfo[msg.sender];
        require(user.amount >= amount, "StakingPool: insufficient stake");

        // Step 1: 更新全局奖励
        _updatePool();

        // Step 2: 结算 KK 奖励
        uint256 pending = _pendingReward(msg.sender);
        if (pending > 0) {
            _safeMintKK(msg.sender, pending);
        }

        // Step 3: 计算要销毁的 lpShares（按比例）
        //         lpSharesToBurn = amount / user.amount * user.lpShares
        uint256 lpSharesToBurn = (amount * user.lpShares) / user.amount;

        // Step 4: 从借贷市场提取 ETH（含利息）
        uint256 ethBefore = address(this).balance;
        lendingPool.withdraw(lpSharesToBurn);
        uint256 ethReceived = address(this).balance - ethBefore;

        // 利息 = 实际收到 - 原始质押数量
        uint256 interest = ethReceived > amount ? ethReceived - amount : 0;

        // Step 5: 更新用户状态
        user.amount -= amount;
        user.lpShares -= lpSharesToBurn;
        user.rewardDebt = (user.amount * accRewardPerShare) / PRECISION;

        totalStaked -= amount;

        // Step 6: 发送 ETH 给用户
        (bool ok, ) = msg.sender.call{value: ethReceived}("");
        require(ok, "StakingPool: ETH transfer failed");

        emit Withdrawn(msg.sender, amount, lpSharesToBurn, interest);
    }

    /**
     * @dev 紧急提现（不领取 KK 奖励，直接提走本金+利息）
     *      用于在出现问题时让用户安全退出。
     *      注意：不会领取任何待领的 KK 奖励，但本金和利息不受影响。
     */
    function emergencyWithdraw() external nonReentrant {
        UserInfo storage user = userInfo[msg.sender];
        require(user.amount > 0, "StakingPool: no stake");

        uint256 amount = user.amount;
        uint256 lpShares = user.lpShares;

        // 清零用户状态
        user.amount = 0;
        user.lpShares = 0;
        user.rewardDebt = 0;
        totalStaked -= amount;

        // 从借贷市场提取
        uint256 ethBefore = address(this).balance;
        lendingPool.withdraw(lpShares);
        uint256 ethReceived = address(this).balance - ethBefore;

        (bool ok, ) = msg.sender.call{value: ethReceived}("");
        require(ok, "StakingPool: ETH transfer failed");

        emit Withdrawn(msg.sender, amount, lpShares, ethReceived - amount);
    }

    // ============ 查询函数 ============

    /**
     * @dev 查询用户待领的 KK Token 奖励
     *
     *      计算公式：
     *      pending = user.amount * accRewardPerShare / PRECISION - user.rewardDebt
     *
     *      为什么是这个公式？
     *
     *      设：
     *      - 用户质押量为 A
     *      - 当前累计单位奖励为 APS_now
     *      - 用户上次结算时的累计单位奖励为 APS_last
     *      - 用户 rewardDebt = A * APS_last / PRECISION
     *
     *      则用户应得的总奖励 = A * APS_now / PRECISION
     *      已领取/已结算 = A * APS_last / PRECISION = rewardDebt
     *      待领取 = 总奖励 - 已结算 = A * APS_now / PRECISION - rewardDebt
     *
     * @param _user 用户地址
     * @return 待领的 KK Token 数量
     */
    function pendingReward(address _user) external view returns (uint256) {
        return _pendingReward(_user);
    }

    // ============ 内部函数 ============

    /**
     * @dev 更新全局奖励状态
     *
     *      这是整个合约最核心的函数。它在每次用户操作前被调用，
     *      确保 accRewardPerShare 反映最新的区块奖励。
     *
     *      计算逻辑：
     *      1. 计算经过的区块数
     *      2. 如果 totalStaked == 0，跳过（没人质押时奖励不分配，这些区块的奖励永久丢失）
     *      3. 计算这段时间的奖励：blocksElapsed * REWARD_PER_BLOCK
     *      4. 计算每单位质押量的奖励：newRewards / totalStaked
     *      5. 累加到 accRewardPerShare
     *
     *      精度处理：
     *      - 所有计算乘以 PRECISION (1e18) 保存小数精度
     *      - newRewards * PRECISION / totalStaked 得到每单位质押的奖励（18 位精度）
     */
    function _updatePool() private {
        uint256 currentBlock = block.number;

        if (currentBlock <= lastBlock) {
            return; // 同一区块内不重复更新
        }

        uint256 blocksElapsed = currentBlock - lastBlock;

        if (totalStaked > 0) {
            // 计算这段时间产出的 KK Token 总量
            uint256 newRewards = blocksElapsed * REWARD_PER_BLOCK;

            // 更新累计单位份额奖励
            // accRewardPerShare += newRewards * PRECISION / totalStaked
            // 先乘 PRECISION 再除 totalStaked，保证精度
            accRewardPerShare += (newRewards * PRECISION) / totalStaked;
        }
        // 如果 totalStaked == 0，这些区块的奖励会被跳过（无人认领）

        lastBlock = currentBlock;

        // 注意：这里不实际 mint KK Token，而是让 accRewardPerShare "记账"
        // 实际的 mint 发生在用户 claim/stake/withdraw 时
    }

    /**
     * @dev 计算用户的待领奖励
     */
    function _pendingReward(address _user) private view returns (uint256) {
        UserInfo storage user = userInfo[_user];

        if (user.amount == 0) {
            return 0;
        }

        // 先计算如果现在更新 pool，accRewardPerShare 会是多少
        uint256 acc = accRewardPerShare;

        uint256 currentBlock = block.number;
        if (currentBlock > lastBlock && totalStaked > 0) {
            uint256 blocksElapsed = currentBlock - lastBlock;
            uint256 newRewards = blocksElapsed * REWARD_PER_BLOCK;
            acc += (newRewards * PRECISION) / totalStaked;
        }

        // pending = amount * acc / PRECISION - rewardDebt
        return (user.amount * acc) / PRECISION - user.rewardDebt;
    }

    /**
     * @dev 安全铸造 KK Token
     *      只有铸造成功才返回，失败则回滚整个交易
     */
    function _safeMintKK(address to, uint256 amount) private {
        kkToken.mint(to, amount);
    }

    // ============ receive（仅接受借贷市场返还的 ETH） ============

    /**
     * @dev 接收 ETH
     *      只接受来自借贷市场的 ETH（提现返回），拒绝用户的直接转账。
     *      用户必须通过 stake() 函数质押 ETH，不能直接转账。
     */
    receive() external payable {
        // 只有借贷市场可以向此合约发送 ETH（提取存款时）
        require(msg.sender == address(lendingPool), "StakingPool: use stake() to deposit ETH");
    }
}
