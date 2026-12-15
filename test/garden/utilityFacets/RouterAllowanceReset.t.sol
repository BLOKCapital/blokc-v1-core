// SPDX-License-Identifier: MIT
pragma solidity ^0.8.31;

import { Test } from "forge-std/Test.sol";
import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { TokenOutput, LimitOrderData } from "@pendle/pendle-core-v2-public/contracts/interfaces/IPAllActionTypeV3.sol";

import { UniswapV3Base as ArbUniV3Base } from "src/garden/facets/utilityFacets/arbitrumOne/uniswapV3/UniswapV3Base.sol";
import { IUniswapV3 as IArbUniV3 } from "src/garden/facets/utilityFacets/arbitrumOne/uniswapV3/IUniswapV3.sol";
import { UniswapV3Base as EthUniV3Base } from "src/garden/facets/utilityFacets/ethereum/uniswapV3/UniswapV3Base.sol";
import { IUniswapV3 as IEthUniV3 } from "src/garden/facets/utilityFacets/ethereum/uniswapV3/IUniswapV3.sol";
import { CamelotV3Base } from "src/garden/facets/utilityFacets/arbitrumOne/camelotV3/CamelotV3Base.sol";
import { ICamelotV3 } from "src/garden/facets/utilityFacets/arbitrumOne/camelotV3/ICamelotV3.sol";
import { UniswapV2Base as ArbUniV2Base } from "src/garden/facets/utilityFacets/arbitrumOne/uniswapV2/UniswapV2Base.sol";
import { IUniswapV2 as IArbUniV2 } from "src/garden/facets/utilityFacets/arbitrumOne/uniswapV2/IUniswapV2.sol";
import { UniswapV2Base as EthUniV2Base } from "src/garden/facets/utilityFacets/ethereum/uniswapV2/UniswapV2Base.sol";
import { IUniswapV2 as IEthUniV2 } from "src/garden/facets/utilityFacets/ethereum/uniswapV2/IUniswapV2.sol";
import { TraderJoeV2Base } from "src/garden/facets/utilityFacets/avalanche/traderJoeV2/TraderJoeV2Base.sol";
import { ILBRouter } from "@joe-v2/src/interfaces/ILBRouter.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { PendleV2Base } from "src/garden/facets/utilityFacets/arbitrumOne/pendleV2/PendleV2Base.sol";

contract RTToken is ERC20 {
    constructor(string memory n) ERC20(n, n) { }

    function mint(address to, uint256 a) external {
        _mint(to, a);
    }
}

/// @dev Stand-in router etched at a facet's hard-coded router address. Any swap call pulls `pull` of
///      `tokenIn` from the caller through its allowance (so the facet MUST approve first) and pays
///      `out` of `tokenOut` to the caller, returning `pull` (or [pull, out] for the V2 shape).
contract RTRouter {
    RTToken public tokenIn;
    RTToken public tokenOut;
    uint256 public pull;
    uint256 public out;

    function configure(RTToken i, RTToken o, uint256 p, uint256 outAmt) external {
        tokenIn = i;
        tokenOut = o;
        pull = p;
        out = outAmt;
    }

    fallback(bytes calldata) external returns (bytes memory) {
        tokenIn.transferFrom(msg.sender, address(this), pull);
        tokenOut.mint(msg.sender, out);
        if (msg.sig == 0x8803dbee) {
            // swapTokensForExactTokens(uint256,uint256,address[],address,uint256) -> uint256[]
            uint256[] memory amounts = new uint256[](2);
            amounts[0] = pull;
            amounts[1] = out;
            return abi.encode(amounts);
        }
        return abi.encode(pull);
    }
}

contract RTArbUniV3 is ArbUniV3Base {
    function single(IArbUniV3.UniswapV3ExactOutputSingleParams memory p) external {
        _uniswapV3ExactOutputSingle(p);
    }

    function multi(IArbUniV3.UniswapV3ExactOutputParams memory p) external {
        _uniswapV3ExactOutput(p);
    }
}

contract RTEthUniV3 is EthUniV3Base {
    function single(IEthUniV3.UniswapV3ExactOutputSingleParams memory p) external {
        _uniswapV3ExactOutputSingle(p);
    }

    function multi(IEthUniV3.UniswapV3ExactOutputParams memory p) external {
        _uniswapV3ExactOutput(p);
    }
}

contract RTCamelotV3 is CamelotV3Base {
    function single(ICamelotV3.CamelotV3ExactOutputSingleParams memory p) external {
        _camelotV3ExactOutputSingle(p);
    }

    function multi(ICamelotV3.CamelotV3ExactOutputParams memory p) external {
        _camelotV3ExactOutput(p);
    }
}

contract RTArbUniV2 is ArbUniV2Base {
    function exactOut(IArbUniV2.UniswapV2SwapTokensForExactTokensParams memory p) external {
        _uniswapV2SwapTokensForExactTokens(p);
    }
}

contract RTEthUniV2 is EthUniV2Base {
    function exactOut(IEthUniV2.UniswapV2SwapTokensForExactTokensParams memory p) external {
        _uniswapV2SwapTokensForExactTokens(p);
    }
}

/// @notice R1 (I03/I04): after every exact-output swap the Garden's allowance to the router is 0,
///         with the result unchanged. The router pulls only `SPEND` of the `MAX` approved.
///         Exact-output paths found: Arbitrum + Ethereum UniswapV3 (single, multi), Camelot V3
///         (single, multi), Arbitrum + Ethereum UniswapV2 swapTokensForExactTokens. Not covered:
///         Camelot V2 (exact output unsupported, reverts), SushiSwap V3 (pool callback, no approval),
///         Balancer V3 and TraderJoe V2 (already reset their approvals).
contract RouterAllowanceResetTest is Test {
    address internal constant ARB_UNI_V3_ROUTER = 0xE592427A0AEce92De3Edee1F18E0157C05861564;
    address internal constant ETH_UNI_V3_ROUTER = 0xE592427A0AEce92De3Edee1F18E0157C05861564;
    address internal constant CAMELOT_V3_ROUTER = 0x1F721E2E82F6676FCE4eA07A5958cF098D339e18;
    address internal constant ARB_UNI_V2_ROUTER = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24;
    address internal constant ETH_UNI_V2_ROUTER = 0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D;

    uint256 internal constant MAX = 1000e6;
    uint256 internal constant SPEND = 400e6;
    uint256 internal constant OUT = 5e18;
    uint256 internal constant DEADLINE = type(uint256).max;

    RTToken internal tIn;
    RTToken internal tMid;
    RTToken internal tOut;

    function setUp() public {
        tIn = new RTToken("IN");
        tMid = new RTToken("MID");
        tOut = new RTToken("OUT");
    }

    function _router(address at) internal {
        vm.etch(at, address(new RTRouter()).code);
        RTRouter(at).configure(tIn, tOut, SPEND, OUT);
    }

    function _fund(address garden) internal {
        tIn.mint(garden, MAX);
    }

    function _check(address garden, address router) internal view {
        assertEq(tIn.allowance(garden, router), 0, "router allowance not reset");
        assertEq(tIn.balanceOf(garden), MAX - SPEND, "input spend changed");
        assertEq(tOut.balanceOf(garden), OUT, "output changed");
    }

    function _path3() internal view returns (IArbUniV3.TokenWithFee[] memory p) {
        p = new IArbUniV3.TokenWithFee[](3);
        p[0] = IArbUniV3.TokenWithFee({ token: address(tIn), fee: 500 });
        p[1] = IArbUniV3.TokenWithFee({ token: address(tMid), fee: 3000 });
        p[2] = IArbUniV3.TokenWithFee({ token: address(tOut), fee: 0 });
    }

    // SPEC: R1
    function test_R1_arbUniswapV3_exactOutputSingle_resetsAllowance() public {
        RTArbUniV3 g = new RTArbUniV3();
        _router(ARB_UNI_V3_ROUTER);
        _fund(address(g));
        g.single(IArbUniV3.UniswapV3ExactOutputSingleParams(OUT, MAX, DEADLINE, address(tIn), address(tOut), 500));
        _check(address(g), ARB_UNI_V3_ROUTER);
    }

    // SPEC: R1
    function test_R1_arbUniswapV3_exactOutputMultiHop_resetsAllowance() public {
        RTArbUniV3 g = new RTArbUniV3();
        _router(ARB_UNI_V3_ROUTER);
        _fund(address(g));
        g.multi(IArbUniV3.UniswapV3ExactOutputParams(_path3(), DEADLINE, OUT, MAX));
        _check(address(g), ARB_UNI_V3_ROUTER);
    }

    // SPEC: R1
    function test_R1_ethUniswapV3_exactOutputSingle_resetsAllowance() public {
        RTEthUniV3 g = new RTEthUniV3();
        _router(ETH_UNI_V3_ROUTER);
        _fund(address(g));
        g.single(IEthUniV3.UniswapV3ExactOutputSingleParams(OUT, MAX, DEADLINE, address(tIn), address(tOut), 500));
        _check(address(g), ETH_UNI_V3_ROUTER);
    }

    // SPEC: R1
    function test_R1_ethUniswapV3_exactOutputMultiHop_resetsAllowance() public {
        RTEthUniV3 g = new RTEthUniV3();
        _router(ETH_UNI_V3_ROUTER);
        _fund(address(g));
        IEthUniV3.TokenWithFee[] memory p = new IEthUniV3.TokenWithFee[](3);
        p[0] = IEthUniV3.TokenWithFee({ token: address(tIn), fee: 500 });
        p[1] = IEthUniV3.TokenWithFee({ token: address(tMid), fee: 3000 });
        p[2] = IEthUniV3.TokenWithFee({ token: address(tOut), fee: 0 });
        g.multi(IEthUniV3.UniswapV3ExactOutputParams(p, DEADLINE, OUT, MAX));
        _check(address(g), ETH_UNI_V3_ROUTER);
    }

    // SPEC: R1
    function test_R1_camelotV3_exactOutputSingle_resetsAllowance() public {
        RTCamelotV3 g = new RTCamelotV3();
        _router(CAMELOT_V3_ROUTER);
        _fund(address(g));
        g.single(
            ICamelotV3.CamelotV3ExactOutputSingleParams(
                address(tIn), address(tOut), 0, address(g), DEADLINE, OUT, MAX, 0
            )
        );
        _check(address(g), CAMELOT_V3_ROUTER);
    }

    // SPEC: R1
    function test_R1_camelotV3_exactOutputMultiHop_resetsAllowance() public {
        RTCamelotV3 g = new RTCamelotV3();
        _router(CAMELOT_V3_ROUTER);
        _fund(address(g));
        address[] memory path = new address[](3);
        path[0] = address(tIn);
        path[1] = address(tMid);
        path[2] = address(tOut);
        g.multi(ICamelotV3.CamelotV3ExactOutputParams(path, address(g), DEADLINE, OUT, MAX));
        _check(address(g), CAMELOT_V3_ROUTER);
    }

    // SPEC: R1
    function test_R1_arbUniswapV2_exactOutput_resetsAllowance() public {
        RTArbUniV2 g = new RTArbUniV2();
        _router(ARB_UNI_V2_ROUTER);
        _fund(address(g));
        address[] memory path = new address[](2);
        path[0] = address(tIn);
        path[1] = address(tOut);
        g.exactOut(IArbUniV2.UniswapV2SwapTokensForExactTokensParams(OUT, MAX, path, address(g), DEADLINE));
        _check(address(g), ARB_UNI_V2_ROUTER);
    }

    // SPEC: R1
    function test_R1_ethUniswapV2_exactOutput_resetsAllowance() public {
        RTEthUniV2 g = new RTEthUniV2();
        _router(ETH_UNI_V2_ROUTER);
        _fund(address(g));
        address[] memory path = new address[](2);
        path[0] = address(tIn);
        path[1] = address(tOut);
        g.exactOut(IEthUniV2.UniswapV2SwapTokensForExactTokensParams(OUT, MAX, path, address(g), DEADLINE));
        _check(address(g), ETH_UNI_V2_ROUTER);
    }
}

// ───────────────────────── R3: Pendle PT approve/reset (I01)
// ─────────────────────────

contract RTPendleMarket {
    address public pt;

    constructor(address pt_) {
        pt = pt_;
    }

    function readTokens() external view returns (address, address, address) {
        return (address(0), pt, address(0));
    }
}

/// @dev Pendle router stand-in: pulls the PT through its allowance, as the real router does
///      (here a bit less than approved).
contract RTPendleRouter {
    function swapExactPtForToken(
        address,
        address market,
        uint256 exactPtIn,
        TokenOutput calldata,
        LimitOrderData calldata
    )
        external
        returns (uint256, uint256, uint256)
    {
        (, address pt,) = RTPendleMarket(market).readTokens();
        // pulls 10e18 less than approved, so a missing reset leaves a visible leftover allowance
        RTToken(pt).transferFrom(msg.sender, address(this), exactPtIn - 10e18);
        return (1, 0, 0);
    }
}

contract RTPendle is PendleV2Base {
    function sellPt(address market, uint256 exactPtIn, TokenOutput calldata o, LimitOrderData calldata l) external {
        _pendleV2SwapExactPtForToken(address(this), market, exactPtIn, o, l);
    }
}

/// @notice R3 (I01): selling PT needs PT approved to the router first and reset to 0 after.
///         Fails if PendleV2Base.sol:110-113 (the approve before and the reset after) are removed.
contract PendlePtApprovalTest is Test {
    address internal constant PENDLE_ROUTER = 0x929eC64C34a17401F460460d4B9390518e525bB4;

    RTToken internal pt;
    RTPendle internal garden;
    RTPendleMarket internal market;

    function setUp() public {
        pt = new RTToken("PT");
        garden = new RTPendle();
        market = new RTPendleMarket(address(pt));
        vm.etch(PENDLE_ROUTER, address(new RTPendleRouter()).code);
        pt.mint(address(garden), 100e18);
    }

    // SPEC: R3
    function test_R3_ptSale_succeedsBecausePtIsApproved_andAllowanceResetsToZero() public {
        TokenOutput memory o;
        LimitOrderData memory l;
        garden.sellPt(address(market), 60e18, o, l);
        // (a) the router pulled the PT (only possible with the approval)
        assertEq(pt.balanceOf(address(garden)), 50e18, "PT not sold");
        assertEq(pt.balanceOf(PENDLE_ROUTER), 50e18, "router did not receive PT");
        // (b) nothing left approved
        assertEq(pt.allowance(address(garden), PENDLE_ROUTER), 0, "PT allowance not reset");
    }
}

// ───────────────────────── R1: TraderJoe V2 exact-output
// ─────────────────────────

/// @dev Pulls `pull` of `tokenIn` through the caller's allowance and returns [pull], the router's
///      `amountsIn` shape for swapTokensForExactTokens / swapTokensForExactNATIVE.
contract RTTJRouter {
    RTToken public tokenIn;
    uint256 public pull;

    function configure(RTToken i, uint256 p) external {
        tokenIn = i;
        pull = p;
    }

    fallback(bytes calldata) external returns (bytes memory) {
        tokenIn.transferFrom(msg.sender, address(this), pull);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = pull;
        return abi.encode(amounts);
    }
}

/// @dev LBFactory stand-in: every pair resolves to one fixed address.
contract RTTJFactory {
    fallback(bytes calldata) external returns (bytes memory) {
        return abi.encode(uint16(25), address(0xBEEF), false, false);
    }
}

/// @dev LiquidityPoolRegistry stand-in: every pool is registered.
contract RTTJRegistry {
    fallback(bytes calldata) external returns (bytes memory) {
        return abi.encode(true);
    }
}

contract RTTraderJoe is TraderJoeV2Base {
    function exactTokens(
        uint256 out,
        uint256 maxIn,
        ILBRouter.Path memory p,
        address to,
        uint256 dl
    )
        external
        returns (uint256[] memory)
    {
        return _traderJoeV2SwapTokensForExactTokens(out, maxIn, p, to, dl);
    }

    function exactNative(
        uint256 out,
        uint256 maxIn,
        ILBRouter.Path memory p,
        address payable to,
        uint256 dl
    )
        external
        returns (uint256[] memory)
    {
        return _traderJoeV2SwapTokensForExactNative(out, maxIn, p, to, dl);
    }
}

contract TraderJoeAllowanceResetTest is Test {
    address internal constant TJ_ROUTER = 0x60aE616a2155Ee3d9A68541Ba4544862310933d4;
    address internal constant TJ_FACTORY = 0xb43120c4745967fa9b93E79C149E66B0f2D6Fe0c;
    address internal constant TJ_REGISTRY = 0xBa7898DbE9C2be340197e1fffe85FC5a3B977744;

    uint256 internal constant MAX = 1000e6;
    uint256 internal constant SPEND = 400e6;

    RTToken internal tIn;
    RTToken internal tOut;
    RTTraderJoe internal garden;

    function setUp() public {
        tIn = new RTToken("IN");
        tOut = new RTToken("OUT");
        garden = new RTTraderJoe();
        vm.etch(TJ_ROUTER, address(new RTTJRouter()).code);
        RTTJRouter(TJ_ROUTER).configure(tIn, SPEND);
        vm.etch(TJ_FACTORY, address(new RTTJFactory()).code);
        vm.etch(TJ_REGISTRY, address(new RTTJRegistry()).code);
        tIn.mint(address(garden), MAX);
    }

    function _path() internal view returns (ILBRouter.Path memory p) {
        p.pairBinSteps = new uint256[](1);
        p.pairBinSteps[0] = 25;
        p.versions = new ILBRouter.Version[](1);
        p.tokenPath = new IERC20[](2);
        p.tokenPath[0] = IERC20(address(tIn));
        p.tokenPath[1] = IERC20(address(tOut));
    }

    // SPEC: R1
    function test_R1_traderJoeV2_swapTokensForExactTokens_resetsAllowance() public {
        uint256[] memory r = garden.exactTokens(5e18, MAX, _path(), address(garden), block.timestamp + 1);
        assertEq(r[0], SPEND, "return value changed");
        assertEq(tIn.allowance(address(garden), TJ_ROUTER), 0, "router allowance not reset");
        assertEq(tIn.balanceOf(address(garden)), MAX - SPEND, "input spend changed");
    }

    // SPEC: R1
    function test_R1_traderJoeV2_swapTokensForExactNative_resetsAllowance() public {
        uint256[] memory r = garden.exactNative(5e18, MAX, _path(), payable(address(garden)), block.timestamp + 1);
        assertEq(r[0], SPEND, "return value changed");
        assertEq(tIn.allowance(address(garden), TJ_ROUTER), 0, "router allowance not reset");
        assertEq(tIn.balanceOf(address(garden)), MAX - SPEND, "input spend changed");
    }
}
