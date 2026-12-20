// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SolidaraRwaToken, IBalanceHook} from "./SolidaraRwaToken.sol";

/// @title SolidaraPayouts
/// @notice Pays USDC distributions (rent, coupons, dividends) to the holders of one RWA token, pro rata.
///         The issuer funds a round with one transfer; the contract sees every balance change through the token's
///         hook, so there is no snapshot, no Merkle tree and no loop over holders. Compliance is re-checked when money
///         moves: a frozen or no-longer-verified wallet cannot collect, and what it earned stays reserved for it.
///         A wallet recovered by the token's agent takes its unpaid payouts to the new wallet.
/// @dev    Arc: USDC is both gas and the payout asset. This contract only uses USDC's ERC-20 interface (6 decimals)
///         and never mixes in msg.value (18 decimals). Same accounting as the Stellar module it was ported from.
contract SolidaraPayouts is IBalanceHook, AccessControl, ReentrancyGuard {
    using SafeERC20 for IERC20;

    bytes32 public constant MANAGER_ROLE = keccak256("MANAGER_ROLE");
    /// @dev Precision of the per-share accumulator. With an 18-decimal token and 6-decimal USDC, the largest product
    ///      (balance × accumulator) stays far below 2^256 for any realistic supply.
    uint256 public constant SCALE = 1e30;

    SolidaraRwaToken public immutable token;
    IERC20 public immutable usdc;

    struct Holder {
        uint256 debtMag;
        uint256 owedMag;
        bool excluded;
    }

    uint256 public accMag;
    uint256 public carryMag;
    uint256 public excludedSupply;
    uint256 public pool;
    uint256 public totalDeposited;
    uint256 public totalPaid;
    uint256 public rounds;
    mapping(address => Holder) public holders;

    event PayoutDeposited(uint256 indexed round, address indexed from, uint256 amount, uint256 eligibleSupply, string memo);
    event PayoutClaimed(address indexed holder, uint256 amount);
    event HolderExcluded(address indexed account, bool excluded);

    error OnlyToken();
    error InvalidAmount();
    error NothingEligible();
    error HolderFrozen(address holder);
    error HolderNotVerified(address holder);
    error NothingToClaim();
    error PoolShortfall();
    error NotHooked();

    /// @dev Every money path needs the token to be announcing balance changes to this contract, or shares that moved
    ///      unseen could be paid twice. (The Soroban original's `require_hooked`.)
    modifier hooked() {
        if (address(token.payouts()) != address(this)) revert NotHooked();
        _;
    }

    constructor(SolidaraRwaToken token_, IERC20 usdc_, address admin, address manager) {
        token = token_;
        usdc = usdc_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(MANAGER_ROLE, manager);
    }

    // ---------------------------------------------------------------- issuer

    /// @notice Wallets that hold tokens but must not share payouts (e.g. the issuer's treasury).
    function setExcluded(address account, bool excluded) external onlyRole(MANAGER_ROLE) {
        Holder storage h = holders[account];
        if (h.excluded == excluded) return;
        uint256 bal = token.balanceOf(account);
        _settle(h, bal, bal);
        h.excluded = excluded;
        // Excluded wallets carry no debt; one included again starts earning from now.
        h.debtMag = excluded ? 0 : bal * accMag;
        excludedSupply = excluded ? excludedSupply + bal : excludedSupply - bal;
        emit HolderExcluded(account, excluded);
    }

    /// @notice Shares `amount` USDC (6 decimals) among everyone holding the token right now. Returns the round number.
    function deposit(uint256 amount, string calldata memo) external onlyRole(MANAGER_ROLE) hooked nonReentrant returns (uint256 n) {
        if (amount == 0) revert InvalidAmount();
        uint256 eligible = token.totalSupply() - excludedSupply;
        // At least one whole token must share a deposit, or a dust supply would inflate the accumulator.
        if (eligible < 10 ** token.decimals()) revert NothingEligible();
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        uint256 mag = amount * SCALE + carryMag;
        accMag += mag / eligible;
        carryMag = mag % eligible;
        // Refuse a deposit that would make a later balance change overflow (and so lock every transfer): no wallet
        // can ever hold more than the total supply. Checked arithmetic reverts here instead.
        uint256 maxProduct = token.totalSupply() * accMag; // reverts on overflow
        maxProduct;
        pool += amount;
        totalDeposited += amount;
        n = ++rounds;
        emit PayoutDeposited(n, msg.sender, amount, eligible, memo);
    }

    /// @notice Pays a list of holders without waiting for them to claim. Frozen, unverified or owed-nothing holders
    ///         are skipped and keep their share. Returns the total paid.
    function push(address[] calldata list) external onlyRole(MANAGER_ROLE) hooked nonReentrant returns (uint256 total) {
        for (uint256 i; i < list.length; ++i) {
            address a = list[i];
            if (token.isFrozen(a) || !token.isVerified(a)) continue;
            total += _pay(a, false);
        }
    }

    // ---------------------------------------------------------------- holders

    /// @notice The caller collects what it has earned. Works from any wallet, including a passkey smart account.
    function claim() external hooked nonReentrant returns (uint256 paid) {
        if (token.isFrozen(msg.sender)) revert HolderFrozen(msg.sender);
        if (!token.isVerified(msg.sender)) revert HolderNotVerified(msg.sender);
        paid = _pay(msg.sender, true);
        if (paid == 0) revert NothingToClaim();
    }

    // ---------------------------------------------------------------- views

    /// @notice USDC (6 decimals) `account` could collect now.
    function claimable(address account) external view returns (uint256) {
        Holder memory h = holders[account];
        if (h.excluded) return h.owedMag / SCALE;
        return (h.owedMag + token.balanceOf(account) * accMag - h.debtMag) / SCALE;
    }

    function canClaim(address account) external view returns (bool) {
        return !token.isFrozen(account) && token.isVerified(account);
    }

    // ---------------------------------------------------------------- token hook

    /// @inheritdoc IBalanceHook
    function onBalanceChange(address from, uint256 fromBalance, address to, uint256 toBalance, uint256 amount, Kind kind) external {
        if (msg.sender != address(token)) revert OnlyToken();
        if (from == to) {
            _settle(holders[from], fromBalance, fromBalance);
            return;
        }
        if (from != address(0)) {
            Holder storage hf = holders[from];
            // Over-spending is left to the token's own balance check (ERC20InsufficientBalance), which reverts this call.
            _settle(hf, fromBalance, fromBalance >= amount ? fromBalance - amount : 0);
            if (hf.excluded) excludedSupply -= amount <= fromBalance ? amount : fromBalance;
        }
        if (to != address(0)) {
            Holder storage ht = holders[to];
            _settle(ht, toBalance, toBalance + amount);
            if (ht.excluded) excludedSupply += amount;
            if (kind == Kind.Recovery) {
                // Same investor, new wallet: unpaid payouts move with the tokens.
                ht.owedMag += holders[from].owedMag;
                holders[from].owedMag = 0;
            }
        }
    }

    // ---------------------------------------------------------------- internals

    function _settle(Holder storage h, uint256 balance, uint256 newBalance) private {
        if (h.excluded) {
            h.debtMag = 0;
            return;
        }
        h.owedMag += balance * accMag - h.debtMag;
        h.debtMag = newBalance * accMag;
    }

    /// @dev `strict` (claim) reverts if USDC can't be sent; otherwise (push) the holder is skipped and keeps its share.
    function _pay(address account, bool strict) private returns (uint256 amount) {
        Holder storage h = holders[account];
        uint256 bal = token.balanceOf(account);
        _settle(h, bal, bal);
        amount = h.owedMag / SCALE;
        if (amount == 0) return 0;
        if (amount > pool) {
            if (strict) revert PoolShortfall();
            return 0;
        }
        h.owedMag -= amount * SCALE;
        pool -= amount;
        totalPaid += amount;
        if (strict) {
            usdc.safeTransfer(account, amount);
        } else if (!usdc.trySafeTransfer(account, amount)) {
            // undo: the holder keeps its share
            h.owedMag += amount * SCALE;
            pool += amount;
            totalPaid -= amount;
            return 0;
        }
        emit PayoutClaimed(account, amount);
    }
}
