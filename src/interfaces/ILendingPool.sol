// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

/**
 * @title ILendingPool — 借贷市场接口
 * @notice 定义 StakingPool 与借贷市场交互的标准接口
 *
 * StakingPool 会将用户质押的 ETH 存入借贷市场以赚取额外利息。
 * 任何实现了此接口的借贷协议都可以被集成。
 *
 * 参考：Aave V2 LendingPool.deposit() / Aave V3 Pool.supply()
 *       Compound cETH.mint()
 *
 * 实际集成时，可以替换为：
 * - Aave: 调用 LendingPool.deposit() 存入 aETH
 * - Compound: 调用 CEther.mint() 铸造 cETH
 * - Lido: 调用 Lido.submit() 铸造 stETH
 */
interface ILendingPool {
    /**
     * @dev 存入 ETH 到借贷市场
     * @param user 存款受益人地址
     * @return shares 获得的份额凭证数量
     */
    function deposit(address user) external payable returns (uint256 shares);

    /**
     * @dev 从借贷市场提取 ETH
     * @param shares 要销毁的份额凭证数量
     * @return amount 取回的 ETH 数量
     */
    function withdraw(uint256 shares) external returns (uint256 amount);

    /**
     * @dev 查询用户的存款余额（ETH 计价）
     * @param user 用户地址
     * @return 当前存款本息总额
     */
    function balanceOf(address user) external view returns (uint256);

    /**
     * @dev 查询用户的份额数量
     * @param user 用户地址
     * @return 份额数量
     */
    function sharesOf(address user) external view returns (uint256);
}
