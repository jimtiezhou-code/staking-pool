// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {ILendingPool} from "./interfaces/ILendingPool.sol";

/**
 * @title MockLendingPool — 模拟借贷市场
 * @notice 简化的借贷市场实现，用于演示 StakingPool 的借贷集成。
 *
 * 核心机制：
 * - 用户存入 ETH 获得 shares（份额）
 * - 利息通过 share price 增长来体现
 * - share price = totalAssets / totalShares
 * - 利息来源：协议定期向此合约转入 ETH（模拟借贷收益）
 *
 * 与真实借贷协议的区别：
 * - 真实协议（如 Aave）的利息来自借款人支付的利率
 * - 本模拟合约的利息来自外部转入的 ETH
 *
 * 计算公式（单位累计模式）：
 * - sharePrice = totalAssets / totalShares （当 totalShares > 0 时）
 * - 初始 sharePrice = 1（1 ETH = 1 share）
 * - 利息使 totalAssets 增大 → sharePrice 增长 → 用户份额升值
 */
contract MockLendingPool is ILendingPool {
    // ============ 状态变量 ============

    uint256 public totalShares; // 总份额数
    uint256 public totalAssets_; // 池中 ETH 总额

    mapping(address => uint256) public override sharesOf; // 每个用户的份额数

    // ============ 事件 ============

    event Deposited(address indexed user, uint256 amount, uint256 shares);
    event Withdrawn(address indexed user, uint256 shares, uint256 amount);
    event InterestAdded(uint256 amount);

    // ============ 核心函数 ============

    /**
     * @dev 存入 ETH
     *      首次存入时，shares = amount（1:1 比例）
     *      后续存入时，shares = amount * totalShares / totalAssets
     *
     * @param user 存款受益人
     * @return shares 获得的份额数量
     */
    function deposit(address user) external payable override returns (uint256 shares) {
        require(msg.value > 0, "MockLendingPool: zero deposit");

        uint256 assets = msg.value;

        if (totalShares == 0) {
            // 首次存入：1:1 初始化
            shares = assets;
        } else {
            // 按当前 share price 计算份额
            // shares = assets * totalShares / totalAssets_
            shares = (assets * totalShares) / totalAssets_;
        }
        //     ^ 注意：这里可能出现 0 份额（如果 assets 很小而 totalAssets 很大）
        //     在生产中需要处理这种精度丢失的情况

        require(shares > 0, "MockLendingPool: zero shares");

        totalShares += shares;
        totalAssets_ += assets;
        sharesOf[user] += shares;

        emit Deposited(user, assets, shares);
    }

    /**
     * @dev 提取 ETH（含利息）
     *      提取数量 = shares * totalAssets / totalShares
     *
     * @param shares 要销毁的份额数
     * @return amount 取回的 ETH 数量（含利息）
     */
    function withdraw(uint256 shares) external override returns (uint256 amount) {
        require(shares > 0, "MockLendingPool: zero shares");
        require(sharesOf[msg.sender] >= shares, "MockLendingPool: insufficient shares");

        // 按当前 share price 计算取回金额
        amount = (shares * totalAssets_) / totalShares;

        totalShares -= shares;
        totalAssets_ -= amount;
        sharesOf[msg.sender] -= shares;

        // 发送 ETH
        (bool ok, ) = msg.sender.call{value: amount}("");
        require(ok, "MockLendingPool: ETH transfer failed");

        emit Withdrawn(msg.sender, shares, amount);
    }

    /**
     * @dev 查询用户存款的当前 ETH 价值
     */
    function balanceOf(address user) external view override returns (uint256) {
        if (totalShares == 0) return 0;
        return (sharesOf[user] * totalAssets_) / totalShares;
    }

    // ============ 辅助函数 ============

    /**
     * @dev 添加利息（模拟借贷收益）
     *      任意地址可以向此合约转入 ETH 作为利息
     *      利息会使所有存款人按比例受益
     */
    function addInterest() external payable {
        require(msg.value > 0, "MockLendingPool: zero interest");
        totalAssets_ += msg.value;
        emit InterestAdded(msg.value);
    }

    /**
     * @dev 查看当前 share price（含利息）
     *      sharePrice = totalAssets / totalShares
     *      如果 totalShares == 0，返回 1e18（初始价格）
     */
    function sharePrice() external view returns (uint256) {
        if (totalShares == 0) return 1e18;
        return (totalAssets_ * 1e18) / totalShares;
    }

    /**
     * @dev 接收直接 ETH 转账作为利息
     */
    receive() external payable {
        totalAssets_ += msg.value;
        emit InterestAdded(msg.value);
    }
}
