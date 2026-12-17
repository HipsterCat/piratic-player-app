//
//  HeroCaptionCountryTests.swift
//
//  The country sits beside the other name under the title — «Bad Day · США» — on the
//  Home banner as on the title page, and no longer in the banner's facts line
//  (Sasha, 2026-12-14).
//

import XCTest
@testable import PiraticUI
import PiraticMedia

final class HeroCaptionCountryTests: XCTestCase {

  func testCountryFollowsTheOtherName() {
    XCTAssertEqual(TitleLogoCaption.withCountry("Bad Day", country: "США"), "Bad Day · США")
  }

  func testCountryAloneWithoutAnOtherName() {
    XCTAssertEqual(TitleLogoCaption.withCountry(nil, country: "США"), "США")
    XCTAssertEqual(TitleLogoCaption.withCountry("", country: "США"), "США")
  }

  func testNothingWithoutEither() {
    XCTAssertNil(TitleLogoCaption.withCountry(nil, country: nil))
    XCTAssertNil(TitleLogoCaption.withCountry(nil, country: ""))
  }

  func testBannerFactsLineCanLeaveTheCountryOut() {
    let card = MediaCard(id: 1, posterURL: "", title: "День наперекосяк", country: "США")
    // In the app's language: «США» in Russian, «USA» in English (`CountryName.localized`).
    let country = CountryName.localized("США")
    XCTAssertTrue(HomeHeroText.metaParts(for: card).contains(country))
    XCTAssertFalse(HomeHeroText.metaParts(for: card, genres: 2, includesCountry: false).contains(country))
  }
}
