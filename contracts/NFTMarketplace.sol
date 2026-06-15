// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721URIStorage} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract NFTMarketplace is ERC721URIStorage, Ownable, Pausable, ReentrancyGuard {
    uint256 private _nextTokenId = 1;
    uint256 private _itemsSold;
    uint256 private _activeListings;
    uint256 private _listingPrice = 0.005 ether;
    uint256 private _collectedListingFees;

    bool private _listingTransferInProgress;

    struct MarketItem {
        uint256 tokenId;
        address immutable seller;
        address immutable owner;
        uint256 price;
        bool isSold;
    }

    mapping(uint256 tokenId => MarketItem) private _marketItems;
    mapping(address seller => uint256) private _pendingProceeds;

    event MarketItemCreated(
        uint256 indexed tokenId,
        address indexed seller,
        address indexed owner,
        uint256 price,
        bool isSold
    );
    event MarketItemSold(uint256 indexed tokenId, address indexed seller, address indexed buyer, uint256 price);
    event MarketItemRelisted(uint256 indexed tokenId, address indexed seller, uint256 price);
    event ListingPriceUpdated(uint256 previousPrice, uint256 newPrice);
    event ProceedsWithdrawn(address indexed account, uint256 amount);
    event ListingFeesWithdrawn(address indexed account, uint256 amount);

    error NotListed(uint256 tokenId);
    error AlreadyListed(uint256 tokenId);
    error NotTokenOwner(uint256 tokenId, address caller, address tokenOwner);
    error CannotBuyOwnListing(uint256 tokenId);
    error PriceMustBeAboveZero();
    error IncorrectPrice(uint256 expected, uint256 actual);
    error EmptyTokenURI();
    error NoProceeds();
    error NoListingFees();
    error EthTransferFailed(address recipient, uint256 amount);
    error DirectTransferToMarketplaceDisabled();

    constructor() ERC721("Super NFT", "SNFT") Ownable(msg.sender) {}

    function updateListingPrice(uint256 newListingPrice) external onlyOwner {
        uint256 previousPrice = _listingPrice;
        _listingPrice = newListingPrice;

        emit ListingPriceUpdated(previousPrice, newListingPrice);
    }

    function getListingPrice() external view returns (uint256) {
        return _listingPrice;
    }

    function totalItemsCreated() external view returns (uint256) {
        return _nextTokenId - 1;
    }

    function totalItemsSold() external view returns (uint256) {
        return _itemsSold;
    }

    function activeListings() external view returns (uint256) {
        return _activeListings;
    }

    function collectedListingFees() external view returns (uint256) {
        return _collectedListingFees;
    }

    function pendingProceeds(address seller) external view returns (uint256) {
        return _pendingProceeds[seller];
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function createToken(string calldata tokenURI_, uint256 price)
        external
        payable
        whenNotPaused
        nonReentrant
        returns (uint256)
    {
        if (bytes(tokenURI_).length == 0) revert EmptyTokenURI();
        _validateListing(price);

        uint256 tokenId = _nextTokenId;
        unchecked {
            _nextTokenId = tokenId + 1;
        }

        _mint(_msgSender(), tokenId);
        _setTokenURI(tokenId, tokenURI_);
        _listToken(tokenId, price, _msgSender(), false);

        return tokenId;
    }

    function resellToken(uint256 tokenId, uint256 price) public payable whenNotPaused nonReentrant {
        _validateListing(price);
        if (_isActiveListing(tokenId)) revert AlreadyListed(tokenId);

        address tokenOwner = ownerOf(tokenId);
        if (tokenOwner != _msgSender()) revert NotTokenOwner(tokenId, _msgSender(), tokenOwner);

        _listToken(tokenId, price, _msgSender(), true);
    }

    function reSellToken(uint256 tokenId, uint256 price) external payable {
        resellToken(tokenId, price);
    }

    function createMarketSale(uint256 tokenId) external payable whenNotPaused nonReentrant {
        MarketItem storage item = _marketItems[tokenId];
        if (!_isActiveListing(tokenId)) revert NotListed(tokenId);
        if (item.seller == _msgSender()) revert CannotBuyOwnListing(tokenId);

        uint256 price = item.price;
        if (msg.value != price) revert IncorrectPrice(price, msg.value);

        address seller = item.seller;
        item.owner = _msgSender();
        item.seller = address(0);
        item.isSold = true;

        unchecked {
            _itemsSold += 1;
            _activeListings -= 1;
        }
        _pendingProceeds[seller] += msg.value;

        _safeTransfer(address(this), _msgSender(), tokenId);

        emit MarketItemSold(tokenId, seller, _msgSender(), price);
    }

    function withdrawProceeds() external nonReentrant {
        uint256 amount = _pendingProceeds[_msgSender()];
        if (amount == 0) revert NoProceeds();

        _pendingProceeds[_msgSender()] = 0;
        _sendEth(payable(_msgSender()), amount);

        emit ProceedsWithdrawn(_msgSender(), amount);
    }

    function withdrawListingFees() external onlyOwner nonReentrant {
        uint256 amount = _collectedListingFees;
        if (amount == 0) revert NoListingFees();

        address payable recipient = payable(owner());
        _collectedListingFees = 0;
        _sendEth(recipient, amount);

        emit ListingFeesWithdrawn(recipient, amount);
    }

    function getMarketItem(uint256 tokenId) external view returns (MarketItem memory) {
        MarketItem memory item = _marketItems[tokenId];
        if (item.tokenId == 0) revert NotListed(tokenId);

        return item;
    }

    function getMarketItems() public view returns (MarketItem[] memory) {
        uint256 totalItemCount = _nextTokenId - 1;
        uint256 currentIndex;

        MarketItem[] memory items = new MarketItem[](_activeListings);
        for (uint256 tokenId = 1; tokenId <= totalItemCount;) {
            if (_isActiveListing(tokenId)) {
                items[currentIndex] = _marketItems[tokenId];
                unchecked {
                    currentIndex += 1;
                }
            }

            unchecked {
                tokenId += 1;
            }
        }

        return items;
    }

    function getMyNFTs() public view returns (MarketItem[] memory) {
        return _itemsOwnedBy(_msgSender());
    }

    function getItemsListed() public view returns (MarketItem[] memory) {
        return _itemsListedBy(_msgSender());
    }

    function fetchMarketItems() external view returns (MarketItem[] memory) {
        return getMarketItems();
    }

    function fetchMyNFTs() external view returns (MarketItem[] memory) {
        return _itemsOwnedBy(_msgSender());
    }

    function fetchItemsListed() external view returns (MarketItem[] memory) {
        return _itemsListedBy(_msgSender());
    }

    function _listToken(uint256 tokenId, uint256 price, address seller, bool isRelist) private {
        _marketItems[tokenId] = MarketItem({
            tokenId: tokenId,
            seller: seller,
            owner: address(this),
            price: price,
            isSold: false
        });

        unchecked {
            _activeListings += 1;
        }
        _collectedListingFees += msg.value;

        _listingTransferInProgress = true;
        _transfer(seller, address(this), tokenId);
        _listingTransferInProgress = false;

        if (isRelist) {
            emit MarketItemRelisted(tokenId, seller, price);
        } else {
            emit MarketItemCreated(tokenId, seller, address(this), price, false);
        }
    }

    function _itemsOwnedBy(address account) private view returns (MarketItem[] memory) {
        uint256 totalItemCount = _nextTokenId - 1;
        uint256 itemCount;
        uint256 currentIndex;

        for (uint256 tokenId = 1; tokenId <= totalItemCount;) {
            if (_ownerOf(tokenId) == account) {
                unchecked {
                    itemCount += 1;
                }
            }

            unchecked {
                tokenId += 1;
            }
        }

        MarketItem[] memory items = new MarketItem[](itemCount);
        for (uint256 tokenId = 1; tokenId <= totalItemCount;) {
            if (_ownerOf(tokenId) == account) {
                items[currentIndex] = _marketItems[tokenId];
                unchecked {
                    currentIndex += 1;
                }
            }

            unchecked {
                tokenId += 1;
            }
        }

        return items;
    }

    function _itemsListedBy(address account) private view returns (MarketItem[] memory) {
        uint256 totalItemCount = _nextTokenId - 1;
        uint256 itemCount;
        uint256 currentIndex;

        for (uint256 tokenId = 1; tokenId <= totalItemCount;) {
            MarketItem storage item = _marketItems[tokenId];
            if (_isActiveListing(tokenId) && item.seller == account) {
                unchecked {
                    itemCount += 1;
                }
            }

            unchecked {
                tokenId += 1;
            }
        }

        MarketItem[] memory items = new MarketItem[](itemCount);
        for (uint256 tokenId = 1; tokenId <= totalItemCount;) {
            MarketItem storage item = _marketItems[tokenId];
            if (_isActiveListing(tokenId) && item.seller == account) {
                items[currentIndex] = item;
                unchecked {
                    currentIndex += 1;
                }
            }

            unchecked {
                tokenId += 1;
            }
        }

        return items;
    }

    function _validateListing(uint256 price) private view {
        if (price == 0) revert PriceMustBeAboveZero();
        if (msg.value != _listingPrice) revert IncorrectPrice(_listingPrice, msg.value);
    }

    function _isActiveListing(uint256 tokenId) private view returns (bool) {
        MarketItem storage item = _marketItems[tokenId];
        return item.tokenId != 0 && item.owner == address(this) && !item.isSold;
    }

    function _sendEth(address payable recipient, uint256 amount) private {
        (bool success,) = recipient.call{value: amount}("");
        if (!success) revert EthTransferFailed(recipient, amount);
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address) {
        address previousOwner = _ownerOf(tokenId);
        if (to == address(this) && previousOwner != address(0) && !_listingTransferInProgress) {
            revert DirectTransferToMarketplaceDisabled();
        }

        address from = super._update(to, tokenId, auth);
        MarketItem storage item = _marketItems[tokenId];

        if (item.tokenId != 0) {
            item.owner = to;
            if (to != address(this)) {
                item.seller = address(0);
                item.isSold = true;
            }
        }

        return from;
    }
}