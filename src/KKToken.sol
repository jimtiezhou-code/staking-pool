// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/**
 * @title KKToken — 质押挖矿奖励代币
 * @notice KK Token 是 StakingPool 的激励代币，每个区块产出 10 个。
 *
 * 铸造权限：
 * - 只有 owner（StakingPool 合约）可以调用 mint()
 * - 可以转移 owner 权限（如升级 StakingPool 时）
 *
 * 经济模型：
 * - 每个区块产出 10 KK（≈ 每 12 秒 10 个，以太坊主网）
 * - 由所有质押者按质押金额和时长公平分配
 */
contract KKToken is ERC20, Ownable {
    constructor() ERC20("KK Token", "KK") Ownable(msg.sender) {}

    /**
     * @dev 铸造 KK Token（仅 owner 可调用）
     *      owner 应设置为 StakingPool 合约地址
     * @param to 接收地址
     * @param amount 铸造数量
     */
    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }
}
