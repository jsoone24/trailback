import Foundation
import Testing
@testable import JourneyCore

/// Place names for a reader whose language is neither Korean nor English: the name in the reader's
/// language where the data has one, else the place's own (local) name; Korean and English readers read
/// as before. Every place and name here is made up; the store is built from GeoJSON text in the test.
struct OtherLanguagePlaceNameTests {
  typealias Places = OfflinePlaceStoreTests

  @Test func theReadersFirstLanguageChoosesTheNameLanguages() {
    func languages(_ preferred: [String], english: Bool = false) -> [String] {
      AppLanguage.placeNameLanguages(english: english, preferred: preferred)
    }
    #expect(languages(["ja-JP", "en-US"]) == ["ja", "local"])
    #expect(languages(["es-419"], english: true) == ["es", "local"])
    #expect(languages(["fr-CA", "ko-KR"]) == ["fr", "local"])
    #expect(languages(["zh-Hant-TW"]) == ["zh-hant", "zh", "local"])
    #expect(languages(["zh-TW"]) == ["zh-hant", "zh", "local"])
    #expect(languages(["zh-Hans-CN"]) == ["zh-hans", "zh", "local"])
    // A related code next: Norwegian under `no`, Cantonese under Chinese in its script.
    #expect(languages(["nb-NO"]) == ["nb", "no", "local"] && languages(["nn"]) == ["no", "local"])
    #expect(languages(["yue-Hant-HK"]) == ["zh-hant", "zh", "local"] && languages(["yue-Hans"]) == ["zh-hans", "zh", "local"])
    #expect(OfflineNames.language(ofKey: "name:no") == "no")
    // A language the store keeps no names in reads every place by its own name, not by English.
    #expect(languages(["is-IS"], english: true) == ["local"])
    // Korean and English readers, and a run that knows no preferred language, read as before.
    #expect(languages(["ko-KR", "ja-JP"]) == ["ko", "local"])
    #expect(languages(["en-GB", "fr-FR"], english: true) == ["en", "local"])
    #expect(languages([], english: true) == ["en", "local"] && languages([]) == ["ko", "local"])
    // Only the codes of the capped list are languages: a prefix or a reading is not.
    #expect(OfflineNames.language(ofKey: "name:ja") == "ja" && OfflineNames.language(ofKey: "name:zh-Hant") == "zh-hant")
    #expect(OfflineNames.language(ofKey: "name:prefix") == nil && OfflineNames.language(ofKey: "name:ja-Hira") == nil)
    #expect(OfflineNames.language(ofKey: "name:ko") == nil && OfflineNames.language(ofKey: "name") == nil)
  }

  @Test func aNameInTheReadersLanguageIsShownElseTheOriginalNeverAThirdLanguage() {
    let names = OfflineNames(name: "Zorvamik", ko: "조르바믹", en: "Zorvamik Town", other: ["ja": "ゾルヴァミク", "fr": "Zorvamique"])
    #expect(names.preferred(["ja", "local"]) == "ゾルヴァミク")
    #expect(names.preferred(["fr", "local"]) == "Zorvamique")
    // No Spanish name: the original, not the English or the Korean one.
    #expect(names.preferred(["es", "local"]) == "Zorvamik")
    // The original is read beside a name in the reader's language.
    #expect(names.original(beside: "ゾルヴァミク") == "Zorvamik")
    #expect(names.original(beside: "Zorvamik") == nil)
    // Korean and English readers read exactly as without the other names.
    let plain = OfflineNames(name: "Zorvamik", ko: "조르바믹", en: "Zorvamik Town")
    for order in [["ko", "local"], ["en", "local"], ["ko", "en"]] { #expect(names.preferred(order) == plain.preferred(order)) }
    // A script and a language: the closest first.
    let chinese = OfflineNames(name: "Zorvamik", other: ["zh": "佐尔瓦米克", "zh-hant": "佐爾瓦米克"])
    #expect(chinese.preferred(["zh-hant", "zh", "local"]) == "佐爾瓦米克" && chinese.preferred(["zh-hans", "zh", "local"]) == "佐尔瓦米克")
    // A name kept without other languages decodes as before, and one with none encodes as before.
    let encoded = String(decoding: try! JSONEncoder().encode(plain), as: UTF8.self)
    #expect(!encoded.contains("other"))
    #expect(OfflineNames(name: "A", other: [:]).other == nil)
    // A place named only in the reader's language has a name; one with none at all has none.
    #expect(!OfflineNames(other: ["ja": "ゾルヴァミク"]).isEmpty && OfflineNames(other: [:]).isEmpty && OfflineNames().isEmpty)
  }

  @Test func aPlaceNamedOnlyInOtherLanguagesIsLeftOutOfTheStoreAsBefore() throws {
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Places.build(places: Self.features() + [
      Places.feature("node", 50, ["place": "village", "name:ja": "ベルクナ"], point: (10.03, 20.03)),
      Places.feature("way", 51, ["aeroway": "aerodrome", "name:fr": "Aérodrome de Velkuna"], rings: [Places.square(40, 40, 6)]),
    ], in: folder)
    #expect(Places.query(store.url, "SELECT count(*) FROM place WHERE osm IN (200, 205)") == [["0"]])
    #expect(Places.query(store.url, "SELECT count(*) FROM airport WHERE id = 205") == [["0"]])
    #expect(Places.query(store.url, "SELECT count(*) FROM place_name WHERE osm IN (200, 205)") == [["0"]])
  }

  /// A town, a park and an airfield with names in several languages, readings and other tags among them.
  static func features() -> [String] {
    [
      Places.feature("node", 1, ["place": "town", "name": "Zorvamik", "name:ko": "조르바믹", "name:en": "Zorvamik Town",
                                 "name:ja": "ゾルヴァミク", "name:ja-Hira": "ぞるう゛ぁみく", "name:prefix": "Town of", "name:ES": "Zorvámico"],
                     point: (10.010, 20.010)),
      Places.feature("way", 2, ["leisure": "park", "name": "Quellfeld Park", "name:fr": "Parc de Quellfeld", "wikidata": "Q900001"],
                     rings: [Places.square(0, 0, 4)]),
      Places.feature("way", 3, ["aeroway": "aerodrome", "iata": "ZQV", "name": "Zorvamik Airfield", "name:ja": "ゾルヴァミク飛行場"],
                     rings: [Places.square(30, 30, 6)]),
    ]
  }

  @Test func theStoreKeepsEveryListedLanguageAndAnswersOnlyInTheReadersOwn() throws {
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (korean, _) = try Places.build(places: Self.features(), in: folder)
    let url = korean.url
    #expect(Places.query(url, "SELECT osm, lang, name FROM place_name ORDER BY osm, lang") == [
      ["4", "es", "Zorvámico"], ["4", "ja", "ゾルヴァミク"], ["9", "fr", "Parc de Quellfeld"], ["13", "ja", "ゾルヴァミク飛行場"],
    ])
    #expect(Places.query(url, "SELECT value FROM meta WHERE key = 'name_languages'") == [["es,fr,ja"]])
    let spot = try GeoCoordinate(latitude: 10.002, longitude: 20.002)

    // A Korean reader's answers carry no other language, and keep the store's build as their names' build.
    #expect(korean.nameLanguages.isEmpty && korean.namesID == korean.buildID)
    let inKorean = try #require(try korean.placeName(at: spot))
    #expect(inKorean.names.other == nil && inKorean.settlementNames?.other == nil)

    let japanese = try OfflinePlaceStore.open(url, languages: ["ja", "local"]), french = try OfflinePlaceStore.open(url, languages: ["fr", "local"])
    #expect(japanese.nameLanguages == ["ja"] && japanese.namesID != japanese.buildID && japanese.buildID == korean.buildID)
    let inJapanese = try #require(try japanese.placeName(at: spot))
    // The same answer, only with the reader's language added.
    #expect(inJapanese.name == inKorean.name && inJapanese.settlement == inKorean.settlement)
    #expect(inJapanese.names.other == nil && inJapanese.settlementNames?.other == ["ja": "ゾルヴァミク"])
    #expect(inJapanese.settlementNames?.preferred(["ja", "local"]) == "ゾルヴァミク")
    let inFrench = try #require(try french.placeName(at: spot))
    #expect(inFrench.names.preferred(["fr", "local"]) == "Parc de Quellfeld" && inFrench.settlementNames?.preferred(["fr", "local"]) == "Zorvamik")
    let airport = try #require(try japanese.airports(in: .world).first)
    let koreanAirport = try korean.airports(in: .world).first
    #expect(airport.names.other == ["ja": "ゾルヴァミク飛行場"] && koreanAirport?.names.other == nil)
    let park = try #require(try french.landmarks(in: .world, minRank: 0).first { $0.key == 9 })
    #expect(park.names.other == ["fr": "Parc de Quellfeld"])
    #expect(try french.reader().names(of: [9], at: [:])[9]?.other == ["fr": "Parc de Quellfeld"])
  }

  @Test func thePackHoldsEachLanguageApartAndAnswersAsTheStore() throws {
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Places.build(places: Self.features(), in: folder)
    let out = folder.appending(path: "pack")
    let report = try HostedPlacePack.export(store: store.url, to: out)
    #expect(report.languages.map(\.code) == ["en", "es", "fr", "ja", "ko"])
    let files = try FileManager.default.contentsOfDirectory(atPath: out.path)
    #expect(files.contains("names.ja.dir") && files.contains("names.ja.blk") && files.contains("names.es.blk"))
    let spot = try GeoCoordinate(latitude: 10.002, longitude: 20.002)
    for languages in [["ja", "local"], ["fr", "local"], ["ko", "local"]] {
      let fromStore = try OfflinePlaceStore.open(store.url, languages: languages)
      let fromPack = try OfflinePlaceStore.open(pack: out, languages: ["ko", "en"] + languages.filter { $0 != "local" && $0 != "ko" })
      #expect(fromPack.nameLanguages == fromStore.nameLanguages)
      #expect(try fromPack.placeName(at: spot) == fromStore.placeName(at: spot))
      #expect(try fromPack.airports(in: .world) == fromStore.airports(in: .world))
      #expect(try fromPack.landmarks(in: .world, minRank: 0) == fromStore.landmarks(in: .world, minRank: 0))
    }
  }

  @Test func otherNamesAddedToAStoreKeepEveryOtherRowAndItsBuild() throws {
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    let (store, _) = try Places.build(places: Self.features(), in: folder)
    let before = Places.query(store.url, "SELECT osm, name, name_ko, name_en FROM place ORDER BY osm")
    let kept = try OfflinePlaceStoreBuilder.addOtherNames(store.url, names: [
      (key: 4, language: "de", name: "Zorwamik"), (key: 13, language: "es", name: "Aeródromo de Zorvamik"),
      (key: 777, language: "de", name: "Not in the store"), (key: 4, language: "prefix", name: "Town of"),
    ], source: "test", temporaryFolder: folder.appending(path: "work"))
    #expect(kept == ["de": 1, "es": 1])
    #expect(Places.query(store.url, "SELECT osm, lang, name FROM place_name ORDER BY osm, lang") == [["4", "de", "Zorwamik"], ["13", "es", "Aeródromo de Zorvamik"]])
    #expect(Places.query(store.url, "SELECT osm, name, name_ko, name_en FROM place ORDER BY osm") == before)
    let filled = try OfflinePlaceStore.open(store.url, languages: ["de", "local"])
    // The build stays, so Korean and English readers' kept names stay current; a German reader's names
    // depend on the German names now there, and are made again.
    #expect(filled.buildID == store.buildID && filled.nameLanguages == ["de"] && filled.namesID != store.namesID)
    let korean = try OfflinePlaceStore.open(store.url, languages: ["ko", "local"]), english = try OfflinePlaceStore.open(store.url, languages: ["en", "local"])
    #expect(korean.namesID == store.namesID && english.namesID == store.namesID)
    #expect(try filled.placeName(at: GeoCoordinate(latitude: 10.002, longitude: 20.002))?.settlementNames?.preferred(["de", "local"]) == "Zorwamik")
  }

  @Test func anOPLLineGivesItsKeyAndItsNamesInListedLanguages() {
    func parse(_ line: String) -> (key: Int64, names: [String: String])? {
      Array(line.utf8).withUnsafeBufferPointer { OfflinePlaceStoreBuilder.otherNames(oplLine: $0) }
    }
    let found = parse("r42 Tname=Zorvamik,name:ja=%30be%%30eb%,name:fr=Zorvamique%20%Est,name:prefix=Town")
    #expect(found?.key == 42 * 4 + 2 && found?.names == ["ja": "ゾル", "fr": "Zorvamique Est"])
    #expect(parse("n7 Tname=Zorvamik x20.0 y10.0") == nil)
    // Two keys for one language that differ only in case: the lowercase key's name, in either order.
    #expect(parse("n8 Tname:ES=Upper,name:es=Lower")?.names == ["es": "Lower"])
    #expect(parse("n8 Tname:es=Lower,name:ES=Upper")?.names == ["es": "Lower"])
    #expect(OfflineNames.otherNames([(key: "name:zh-Hant", value: "A"), (key: "name:zh-HANT", value: "B")]) == ["zh-hant": "B"])
    #expect(OfflineNames.otherNames([(key: "name:zh-HANT", value: "B"), (key: "name:zh-Hant", value: "A")]) == ["zh-hant": "B"])
    #expect(parse("w9 Tname:es=Zorvámico")?.key == 37)
  }

  @Test func spotsNamedForAnotherReaderKeepItsLanguageAndAKoreanReaderKeepsNone() async throws {
    let fixture = try ArchiveFixture(); defer { fixture.clean() }
    let (library, trip, spot) = try await OfflinePlaceNameTests.library(fixture)
    let folder = try Places.folder(); defer { try? FileManager.default.removeItem(at: folder) }
    var features = OfflinePlaceNameTests.places(around: spot)
    features[1] = Places.feature("node", 9, ["place": "city", "name": "Testville", "name:ko": "시험시", "name:es": "Villaprueba"],
                                 point: (spot.latitude + 0.01, spot.longitude + 0.01))
    let (korean, _) = try Places.build(places: features, in: folder)
    let key = OfflinePlaceNameSet.key(spot)
    let inKorean = try #require(try await library.nameOfflinePlaces(tripID: trip, places: korean))
    #expect(inKorean.names[key]?.settlementNames?.other == nil && inKorean.storeBuildID == korean.buildID)

    // The reader's language changes: the kept names are asked again and carry it.
    let spanish = try OfflinePlaceStore.open(korean.url, languages: ["es", "local"])
    #expect(try await library.tripsWithUnlocalizedPlaceNames(buildID: spanish.namesID) == [trip])
    _ = try await library.localizeOfflinePlaceNames(tripID: trip, places: spanish)
    let inSpanish = try #require(try await library.offlinePlaceNames(tripID: trip))
    let entry = try #require(inSpanish.names[key])
    #expect(entry.name == "시험 공원" && entry.settlement == "시험시" && entry.settlementNames?.preferred(["es", "local"]) == "Villaprueba")
    #expect(entry.names?.preferred(["es", "local"]) == "Test Park")
    #expect(try await library.tripsWithUnlocalizedPlaceNames(buildID: spanish.namesID).isEmpty)

    // Back to Korean: the Spanish names are dropped and the kept names read as at first.
    _ = try await library.localizeOfflinePlaceNames(tripID: trip, places: korean)
    #expect(try await library.offlinePlaceNames(tripID: trip)?.names == inKorean.names)
  }
}
