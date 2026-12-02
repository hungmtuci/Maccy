import AppKit
import CryptoKit
import Foundation
import Testing
@testable import Maccy

@MainActor
struct CustomForkRegressionTests {
  @Test("Pins without a free key receive empty shortcuts (#1611)")
  func pinWithoutFreeKeyHasNoShortcuts() {
    #expect(KeyShortcut.create(character: "").isEmpty)
    #expect(KeyShortcut.create(character: "a").count == 3)
  }

  @Test("Compact yyyyMMdd and DD/YYYY date normalization in SnippetTemplateEngine")
  func snippetDateNormalizationAndPreview() {
    var comps = DateComponents()
    comps.calendar = Calendar(identifier: .gregorian)
    comps.timeZone = TimeZone.current
    comps.year = 2026
    comps.month = 12
    comps.day = 2
    let fixedDate = comps.date!

    #expect(SnippetTemplateEngine.normalizeDateFormat("DD/MM/YYYY") == "dd/MM/yyyy")
    #expect(SnippetTemplateEngine.normalizeDateFormat("yyyyMMdd") == "yyyyMMdd")

    let evaluated = SnippetTemplateEngine.evaluateMacros(
      in: "ID-{date:yyyyMMdd}-{date:DD/MM/YYYY}",
      clipboardString: "clip",
      now: fixedDate
    )
    #expect(evaluated == "ID-20261202-02/12/2026")
  }

  @Test("SnippetStore JSON backup export and reload preserves fidelity")
  func snippetJSONBackupRoundtrip() throws {
    let col = SnippetCollection(name: "TestCol", icon: "folder.fill", keywordPrefix: "", keywordSuffix: "")
    let item = SnippetItem(
      collectionId: col.id,
      name: "Phone",
      abbreviation: "dt",
      content: "0901234567",
      contentMode: .plainText,
      triggerMode: .immediate,
      caseMode: .ignoreCase,
      wholeWord: false
    )
    let data = try SnippetImporter.exportToJSONData(collections: [col], items: [item])
    let reloaded = try SnippetImporter.loadFromJSONData(data, fileName: "backup.json")
    #expect(reloaded.collections.count == 1)
    #expect(reloaded.collections[0].name == "TestCol")
    #expect(reloaded.collections[0].items.count == 1)
    #expect(reloaded.collections[0].items[0].abbreviation == "dt")
    #expect(reloaded.collections[0].items[0].content == "0901234567")
  }

  @Test("Snippet AES-256-GCM cloud encryption/decryption roundtrip")
  func snippetEncryptionRoundtrip() throws {
    let passphrase = "test-passphrase-maccy-sync"
    let key = SymmetricKey(data: SHA256.hash(data: Data(("MaccySync-AES256-v1:" + passphrase).utf8)))
    let plaintext = "Nội dung snippet bí mật 20261202"
    let sealed = try AES.GCM.seal(Data(plaintext.utf8), using: key)
    let combined = try #require(sealed.combined)
    let box = try AES.GCM.SealedBox(combined: combined)
    let opened = try AES.GCM.open(box, using: key)
    #expect(String(data: opened, encoding: .utf8) == plaintext)
  }

  @Test("SnippetStore immediate and delimiter buckets index abbreviations")
  func snippetStoreBucketIndexing() {
    let store = SnippetStore()
    let col = store.createCollection(name: "BucketTest")
    _ = store.createItem(
      in: col.id,
      name: "DT",
      abbreviation: "dt",
      content: "0912345678",
      triggerMode: .immediate
    )
    _ = store.createItem(
      in: col.id,
      name: "SDT",
      abbreviation: "sdt",
      content: "0987654321",
      triggerMode: .immediate
    )
    let bucket = store.immediateCandidates(endingWith: "t")
    let abbrs = Set(bucket.map(\.effectiveAbbreviation))
    #expect(abbrs.contains("dt"))
    #expect(abbrs.contains("sdt"))
  }

  @Test("CloudSync encrypted snippet file decodes cleanly with SnippetSyncDatabase")
  func snippetSyncDatabaseCodable() throws {
    let col = SnippetCollection(name: "SyncCol")
    var item = SnippetItem(collectionId: col.id, name: "Enc", abbreviation: ";sec", content: "")
    let key = SymmetricKey(data: SHA256.hash(data: Data("MaccySync-AES256-v1:pass".utf8)))
    item.encryptedContent = try AES.GCM.seal(Data("{\"content\":\"secret\"}".utf8), using: key).combined
    item.isPayloadEncrypted = true
    let db = SnippetSyncDatabase(
      version: 1,
      updatedAt: Date.now,
      deviceName: "TestMac",
      collections: [col.id: col],
      items: [item.id: item]
    )
    let encoded = try JSONEncoder().encode(db)
    let decoded = try JSONDecoder().decode(SnippetSyncDatabase.self, from: encoded)
    let decodedItem = try #require(decoded.items[item.id])
    #expect(decodedItem.isPayloadEncrypted == true)
    let box = try AES.GCM.SealedBox(combined: try #require(decodedItem.encryptedContent))
    let plain = try AES.GCM.open(box, using: key)
    #expect(String(data: plain, encoding: .utf8) == "{\"content\":\"secret\"}")
  }
}
