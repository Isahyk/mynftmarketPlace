import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { network } from "hardhat";
import { getAddress, parseEther } from "viem";

describe("NFTMarketplace", async function () {
  const { viem, networkHelpers } = await network.create();
  const publicClient = await viem.getPublicClient();

  const TOKEN_PRICE = parseEther("1");
  const UPDATED_TOKEN_PRICE = parseEther("1.5");
  const TOKEN_URI = "ipfs://market-token-1";

  function assertSameAddress(actual: string, expected: string) {
    assert.equal(getAddress(actual), getAddress(expected));
  }

  async function deployMarketplaceFixture() {
    const [deployer, seller, buyer, other] = await viem.getWalletClients();
    const marketplace = await viem.deployContract("NFTMarketplace");
    const listingPrice = await marketplace.read.getListingPrice();

    return { marketplace, deployer, seller, buyer, other, listingPrice };
  }

  async function createListedTokenFixture() {
    const fixture = await deployMarketplaceFixture();
    const { marketplace, seller, listingPrice } = fixture;

    await marketplace.write.createToken([TOKEN_URI, TOKEN_PRICE], {
      account: seller.account,
      value: listingPrice,
    });

    return fixture;
  }

  async function createSoldTokenFixture() {
    const fixture = await createListedTokenFixture();
    const { marketplace, buyer } = fixture;

    await marketplace.write.createMarketSale([1n], {
      account: buyer.account,
      value: TOKEN_PRICE,
    });

    return fixture;
  }

  it("mints a token and lists it for sale", async function () {
    const { marketplace, seller, listingPrice } =
      await networkHelpers.loadFixture(deployMarketplaceFixture);

    await viem.assertions.emitWithArgs(
      marketplace.write.createToken([TOKEN_URI, TOKEN_PRICE], {
        account: seller.account,
        value: listingPrice,
      }),
      marketplace,
      "MarketItemCreated",
      [1n, seller.account.address, marketplace.address, TOKEN_PRICE, false],
    );

    assertSameAddress(await marketplace.read.ownerOf([1n]), marketplace.address);
    assert.equal(await marketplace.read.totalItemsCreated(), 1n);
    assert.equal(await marketplace.read.activeListings(), 1n);
    assert.equal(await marketplace.read.collectedListingFees(), listingPrice);

    const marketItems = await marketplace.read.getMarketItems();
    assert.equal(marketItems.length, 1);
    assert.equal(marketItems[0].tokenId, 1n);
    assertSameAddress(marketItems[0].seller, seller.account.address);
    assertSameAddress(marketItems[0].owner, marketplace.address);
    assert.equal(marketItems[0].price, TOKEN_PRICE);
    assert.equal(marketItems[0].isSold, false);
  });

  it("rejects invalid listings", async function () {
    const { marketplace, seller, listingPrice } =
      await networkHelpers.loadFixture(deployMarketplaceFixture);

    await viem.assertions.revertWithCustomError(
      marketplace.write.createToken([TOKEN_URI, 0n], {
        account: seller.account,
        value: listingPrice,
      }),
      marketplace,
      "PriceMustBeAboveZero",
    );

    await viem.assertions.revertWithCustomErrorWithArgs(
      marketplace.write.createToken([TOKEN_URI, TOKEN_PRICE], {
        account: seller.account,
        value: listingPrice - 1n,
      }),
      marketplace,
      "IncorrectPrice",
      [listingPrice, listingPrice - 1n],
    );
  });

  it("sells a listed token and credits seller proceeds", async function () {
    const { marketplace, seller, buyer, listingPrice } =
      await networkHelpers.loadFixture(createListedTokenFixture);

    await viem.assertions.emitWithArgs(
      marketplace.write.createMarketSale([1n], {
        account: buyer.account,
        value: TOKEN_PRICE,
      }),
      marketplace,
      "MarketItemSold",
      [1n, seller.account.address, buyer.account.address, TOKEN_PRICE],
    );

    assertSameAddress(await marketplace.read.ownerOf([1n]), buyer.account.address);
    assert.equal(await marketplace.read.pendingProceeds([seller.account.address]), TOKEN_PRICE);
    assert.equal(await marketplace.read.totalItemsSold(), 1n);
    assert.equal(await marketplace.read.activeListings(), 0n);

    const marketItems = await marketplace.read.getMarketItems();
    assert.equal(marketItems.length, 0);

    const buyerItems = await marketplace.read.getMyNFTs({
      account: buyer.account,
    });
    assert.equal(buyerItems.length, 1);
    assertSameAddress(buyerItems[0].owner, buyer.account.address);
    assert.equal(
      await publicClient.getBalance({ address: marketplace.address }),
      listingPrice + TOKEN_PRICE,
    );
  });

  it("prevents a seller from buying their own active listing", async function () {
    const { marketplace, seller } =
      await networkHelpers.loadFixture(createListedTokenFixture);

    await viem.assertions.revertWithCustomErrorWithArgs(
      marketplace.write.createMarketSale([1n], {
        account: seller.account,
        value: TOKEN_PRICE,
      }),
      marketplace,
      "CannotBuyOwnListing",
      [1n],
    );
  });

  it("allows a buyer to resell an owned token", async function () {
    const { marketplace, buyer, listingPrice } =
      await networkHelpers.loadFixture(createSoldTokenFixture);

    await viem.assertions.emitWithArgs(
      marketplace.write.resellToken([1n, UPDATED_TOKEN_PRICE], {
        account: buyer.account,
        value: listingPrice,
      }),
      marketplace,
      "MarketItemRelisted",
      [1n, buyer.account.address, UPDATED_TOKEN_PRICE],
    );

    assertSameAddress(await marketplace.read.ownerOf([1n]), marketplace.address);
    assert.equal(await marketplace.read.activeListings(), 1n);

    const listedItems = await marketplace.read.getItemsListed({
      account: buyer.account,
    });
    assert.equal(listedItems.length, 1);
    assertSameAddress(listedItems[0].seller, buyer.account.address);
    assert.equal(listedItems[0].price, UPDATED_TOKEN_PRICE);
  });

  it("withdraws seller proceeds without mixing them with listing fees", async function () {
    const { marketplace, seller, listingPrice } =
      await networkHelpers.loadFixture(createSoldTokenFixture);

    await marketplace.write.withdrawProceeds({
      account: seller.account,
    });

    assert.equal(await marketplace.read.pendingProceeds([seller.account.address]), 0n);
    assert.equal(
      await publicClient.getBalance({ address: marketplace.address }),
      listingPrice,
    );
  });

  it("lets the owner withdraw listing fees", async function () {
    const { marketplace, deployer, listingPrice } =
      await networkHelpers.loadFixture(createSoldTokenFixture);

    await viem.assertions.emitWithArgs(
      marketplace.write.withdrawListingFees({
        account: deployer.account,
      }),
      marketplace,
      "ListingFeesWithdrawn",
      [deployer.account.address, listingPrice],
    );

    assert.equal(await marketplace.read.collectedListingFees(), 0n);
    assert.equal(
      await publicClient.getBalance({ address: marketplace.address }),
      TOKEN_PRICE,
    );
  });

  it("blocks accidental direct transfers into marketplace custody", async function () {
    const { marketplace, buyer } =
      await networkHelpers.loadFixture(createSoldTokenFixture);

    await viem.assertions.revertWithCustomError(
      marketplace.write.transferFrom(
        [buyer.account.address, marketplace.address, 1n],
        { account: buyer.account },
      ),
      marketplace,
      "DirectTransferToMarketplaceDisabled",
    );
  });
});
