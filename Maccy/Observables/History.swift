// swiftlint:disable file_length
import AppKit.NSRunningApplication
import Defaults
import Foundation
import Logging
import Observation
import Sauce
import Settings
import SwiftData

@Observable
class History: ItemsContainer { // swiftlint:disable:this type_body_length
  static let shared = History()
  let logger = Logger(label: "org.p0deje.Maccy")

  var pasteStack: PasteStack?

  var items: ConcatenatedCollection<HistoryItemDecorator> {
    switch Defaults[.pinTo] {
    case .top:
      ConcatenatedCollection(pinnedItems, unpinnedItems)
    case .bottom:
      ConcatenatedCollection(unpinnedItems, pinnedItems)
    }
  }
  var pinnedItems: [HistoryItemDecorator] {
    let base = searchQuery.isEmpty ? allPinnedItems : filteredPinnedItems
    if CloudSyncManager.shared.filterOnlySynced {
      return base.filter(\.isSynced)
    }
    return base
  }
  var unpinnedItems: [HistoryItemDecorator] {
    let base = searchQuery.isEmpty ? allUnpinnedItems : filteredUnpinnedItems
    if CloudSyncManager.shared.filterOnlySynced {
      return base.filter(\.isSynced)
    }
    return base
  }
  var allDecorators: [HistoryItemDecorator] {
    allPinnedItems + allUnpinnedItems
  }
  var availablePins: [String] { pinManager.availablePins }

  var firstPinnedItem: HistoryItemDecorator? { pinnedItems.first }
  var firstUnpinnedItem: HistoryItemDecorator? { unpinnedItems.first }

  @MainActor
  var mostRecentItem: HistoryItem? {
    let decorators = allDecorators
    if let latest = decorators.max(by: { $0.item.lastCopiedAt < $1.item.lastCopiedAt }) {
      return latest.item
    }

    var descriptor = FetchDescriptor<HistoryItem>(
      sortBy: [SortDescriptor(\HistoryItem.lastCopiedAt, order: .reverse)]
    )
    descriptor.fetchLimit = 1
    return (try? Storage.shared.context.fetch(descriptor))?.first
  }

  var searchQuery: String = "" {
    didSet(previousSearchQuery) {
      guard searchQuery != previousSearchQuery else { return }
      throttler.throttle { [self] in
        updateSearchResults()

        if searchQuery.isEmpty {
          AppState.shared.navigator.select(item: firstUnpinnedItem ?? firstPinnedItem)
        } else {
          AppState.shared.navigator.highlightFirst()
        }

        AppState.shared.popup.needsResize = true
      }
    }
  }

  var pressedShortcutItem: HistoryItemDecorator? {
    guard let event = NSApp.currentEvent else {
      return nil
    }

    let modifierFlags = event.modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting(.capsLock)

    guard HistoryItemAction(modifierFlags) != .unknown else {
      return nil
    }

    let key = Sauce.shared.key(for: Int(event.keyCode))
    return items.first { $0.shortcuts.contains(where: { $0.key == key }) }
  }

  private let search = Search()
  private let sorter = Sorter()
  private let throttler = Throttler(minimumDelay: 0.2)
  private let pinManager = PinManager()
  private var allPinnedItems: [HistoryItemDecorator] { pinManager.pinnedItems }
  private var allUnpinnedItems: [HistoryItemDecorator] = []
  private var filteredPinnedItems: [HistoryItemDecorator] = []
  private var filteredUnpinnedItems: [HistoryItemDecorator] = []

  @ObservationIgnored
  private var sessionLog: [Int: HistoryItem] = [:]

#if DEBUG
  static let isRunningUnitTests =
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    || ProcessInfo.processInfo.processName.contains("swiftpm-testing-helper")
#endif

  init() {
    #if DEBUG
    guard !Self.isRunningUnitTests else { return }
    #endif

    Task {
      for await _ in Defaults.updates(.pasteByDefault, initial: false) {
        updateShortcuts()
      }
    }

    Task {
      for await _ in Defaults.updates(.sortBy, initial: false) {
        try? await load()
      }
    }

    Task {
      for await _ in Defaults.updates(.pinTo, initial: false) {
        try? await load()
      }
    }

    Task {
      for await _ in Defaults.updates(.showSpecialSymbols, initial: false) {
        updateTitlesForSpecialSymbols()
      }
    }

    Task {
      for await _ in Defaults.updates(.imageMaxHeight, initial: false) {
        for item in items {
          item.cleanupImages()
        }
      }
    }
  }

  @MainActor
  func load() async throws {
    let descriptor = FetchDescriptor<HistoryItem>()
    let results = try Storage.shared.context.fetch(descriptor)
    let decorators = sorter.sort(results).map { HistoryItemDecorator($0) }
    pinManager.load(from: decorators)
    allUnpinnedItems = decorators.filter(\.isUnpinned)
    filteredPinnedItems = allPinnedItems
    filteredUnpinnedItems = allUnpinnedItems

    limitHistorySize(to: Defaults[.size])

    updateShortcuts()
    Task {
      AppState.shared.popup.needsResize = true
      await CloudSyncManager.shared.syncNow()
    }
  }

  @MainActor
  func refreshSyncFilter() {
    updateSearchResults()
    if let first = firstUnpinnedItem ?? firstPinnedItem {
      AppState.shared.navigator.select(item: first)
    }
    AppState.shared.popup.needsResize = true
  }

  @MainActor
  private func limitHistorySize(to maxSize: Int) {
    // Never auto-evict synced items when trimming history size
    let safeMax = max(maxSize, 0)
    let unpinnedCandidates = allUnpinnedItems.filter { !$0.isSynced }
    guard unpinnedCandidates.count > safeMax else { return }

    let itemsToEvict = Array(unpinnedCandidates[safeMax...])
    let evictedSet = Set(itemsToEvict)
    for evicted in itemsToEvict {
      CloudSyncManager.shared.handleItemDeleted(evicted.item)
      cleanup(evicted)
      deleteFromStorage(evicted.item)
      sessionLog.removeValues { $0 == evicted.item }
    }
    allUnpinnedItems.removeAll { evictedSet.contains($0) }
    filteredUnpinnedItems.removeAll { evictedSet.contains($0) }
    Storage.shared.context.processPendingChanges()
    try? Storage.shared.context.save()
  }

  @MainActor
  func insertIntoStorage(_ item: HistoryItem) throws {
    logger.info("Inserting item with id '\(item.title)'")
    Storage.shared.context.insert(item)
    Storage.shared.context.processPendingChanges()
    try? Storage.shared.context.save()
  }

  @MainActor
  func addSyncedItemFromCloud(_ item: HistoryItem, syncId: String) -> HistoryItemDecorator? {
    if findSimilarItem(item) != nil {
      return nil
    }
    try? insertIntoStorage(item)
    var hashes = Defaults[.syncedItemHashes]
    hashes.insert(item.contentHash)
    hashes.insert(syncId)
    Defaults[.syncedItemHashes] = hashes

    let decorator: HistoryItemDecorator
    if let pin = item.pin {
      decorator = HistoryItemDecorator(item, shortcuts: KeyShortcut.create(character: pin))
      decorator.isSynced = true
      pinManager.add(decorator)
    } else {
      decorator = HistoryItemDecorator(item)
      decorator.isSynced = true
      insertUnpinned(decorator)
    }

    if searchQuery.isEmpty {
      filteredPinnedItems = allPinnedItems
      filteredUnpinnedItems = allUnpinnedItems
      updateUnpinnedShortcuts()
    } else {
      updateSearchResults()
    }
    AppState.shared.popup.needsResize = true
    return decorator
  }

  @discardableResult
  @MainActor
  func add(_ item: HistoryItem) -> HistoryItemDecorator {
    if #available(macOS 15.0, *) {
      try? History.shared.insertIntoStorage(item)
    }

    var replacedPinnedItem: HistoryItemDecorator?
    var wasSynced = Defaults[.syncedItemHashes].contains(item.contentHash)

    if let existingHistoryItem = findSimilarItem(item) {
      let oldHash = existingHistoryItem.contentHash
      if Defaults[.syncedItemHashes].contains(oldHash) {
        wasSynced = true
      }

      if isModified(item) == nil {
        transferContents(from: existingHistoryItem, to: item)
      }
      item.firstCopiedAt = existingHistoryItem.firstCopiedAt
      item.numberOfCopies += existingHistoryItem.numberOfCopies
      item.pin = existingHistoryItem.pin
      item.title = existingHistoryItem.title
      if !item.fromMaccy {
        item.application = existingHistoryItem.application
      }
      logger.info("Removing duplicate item '\(item.title)'")
      if let existingDecorator = firstStoredItem(where: { $0.item == existingHistoryItem }) {
        if existingDecorator.isSynced {
          wasSynced = true
        }
        cleanup(existingDecorator)
        allUnpinnedItems.removeAll { $0 == existingDecorator }
        if existingDecorator.isPinned {
          replacedPinnedItem = existingDecorator
        }
      }
      deleteFromStorage(existingHistoryItem)
    } else {
      Task {
        Notifier.notify(body: item.title, sound: .write)
      }
    }

    if wasSynced || (item.pin != nil && Defaults[.autoSyncPinnedItems]) {
      Defaults[.syncedItemHashes].insert(item.contentHash)
      wasSynced = true
    }

    limitHistorySize(to: item.pin == nil ? Defaults[.size] - 1 : Defaults[.size])

    sessionLog[Clipboard.shared.changeCount] = item

    let itemDecorator: HistoryItemDecorator
    if let pin = item.pin {
      itemDecorator = HistoryItemDecorator(item, shortcuts: KeyShortcut.create(character: pin))
      itemDecorator.isSynced = wasSynced
      if let replacedPinnedItem {
        pinManager.replace(replacedPinnedItem, with: itemDecorator)
      } else {
        pinManager.add(itemDecorator)
      }
    } else {
      itemDecorator = HistoryItemDecorator(item)
      itemDecorator.isSynced = wasSynced
      insertUnpinned(itemDecorator)
    }

    if searchQuery.isEmpty {
      filteredPinnedItems = allPinnedItems
      filteredUnpinnedItems = allUnpinnedItems
      updateUnpinnedShortcuts()
    } else {
      updateSearchResults()
    }
    AppState.shared.popup.needsResize = true
    return itemDecorator
  }

  @MainActor
  private func withLogging(_ msg: String, _ block: () throws -> Void) rethrows {
    func dataCounts() -> String {
      let historyItemCount = try? Storage.shared.context.fetchCount(FetchDescriptor<HistoryItem>())
      let historyContentCount = try? Storage.shared.context.fetchCount(FetchDescriptor<HistoryItemContent>())
      return "HistoryItem=\(historyItemCount ?? 0) HistoryItemContent=\(historyContentCount ?? 0)"
    }

    if logger.logLevel <= .debug {
      logger.debug("\(msg) Before: \(dataCounts())")
      try? block()
      logger.debug("\(msg) After: \(dataCounts())")
    } else {
      try? block()
    }
  }

  @MainActor
  func clear() {
    withLogging("Clearing history") {
      // Preserve pinned AND synced items when doing normal Clear
      let itemsToRemove = allUnpinnedItems.filter { !$0.isSynced }
      itemsToRemove.forEach { decorator in
        cleanup(decorator)
        deleteFromStorage(decorator.item)
      }
      allUnpinnedItems.removeAll { !$0.isSynced }
      filteredUnpinnedItems.removeAll { !$0.isSynced }
      sessionLog.removeValues { $0.pin == nil && !Defaults[.syncedItemHashes].contains($0.contentHash) }

      Storage.shared.context.processPendingChanges()
      try? Storage.shared.context.save()
    }

    Clipboard.shared.clear()
    AppState.shared.popup.close()
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  @MainActor
  func clearAll() {
    withLogging("Clearing all history") {
      allPinnedItems.forEach(cleanup)
      allUnpinnedItems.forEach(cleanup)
      allUnpinnedItems.removeAll()
      filteredPinnedItems.removeAll()
      filteredUnpinnedItems.removeAll()
      pinManager.removeAll()
      sessionLog.removeAll()

      do {
        let context = Storage.shared.context
        let allItems = try context.fetch(FetchDescriptor<HistoryItem>())
        allItems.forEach { deleteFromStorage($0) }
        let remainingContents = try context.fetch(FetchDescriptor<HistoryItemContent>())
        remainingContents.forEach(context.delete)
      } catch {
        logger.error("Failed to clear storage: \(String(reflecting: error))")
      }
      Storage.shared.context.processPendingChanges()
      try? Storage.shared.context.save()
    }

    Clipboard.shared.clear()
    AppState.shared.popup.close()
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  @MainActor
  func delete(_ item: HistoryItemDecorator?) {
    guard let item else { return }

    CloudSyncManager.shared.handleItemDeleted(item.item)
    cleanup(item)
    withLogging("Removing history item") {
      deleteFromStorage(item.item)
      Storage.shared.context.processPendingChanges()
      try? Storage.shared.context.save()
    }

    pinManager.remove(item)
    allUnpinnedItems.removeAll { $0 == item }
    filteredPinnedItems.removeAll { $0 == item }
    filteredUnpinnedItems.removeAll { $0 == item }
    sessionLog.removeValues { $0 == item.item }

    updateUnpinnedShortcuts()
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  @MainActor
  private func transferContents(from existingItem: HistoryItem, to newItem: HistoryItem) {
    deleteContents(of: newItem)
    newItem.contents = existingItem.contents
    existingItem.contents = []
  }

  @MainActor
  private func deleteFromStorage(_ item: HistoryItem) {
    deleteContents(of: item)
    Storage.shared.context.delete(item)
  }

  @MainActor
  private func deleteContents(of item: HistoryItem) {
    item.contents.forEach(Storage.shared.context.delete)
  }

  @MainActor
  private func cleanup(_ item: HistoryItemDecorator) {
    item.cleanupImages()
  }

  @MainActor
  func select(_ item: HistoryItemDecorator?, flags modifierFlags: NSEvent.ModifierFlags) {
    guard let item else {
      return
    }

    if modifierFlags.isEmpty {
      AppState.shared.popup.close()
      Clipboard.shared.copy(item.item, removeFormatting: Defaults[.removeFormattingByDefault])
      if Defaults[.pasteByDefault] {
        Clipboard.shared.paste()
      }
    } else {
      switch HistoryItemAction(modifierFlags) {
      case .copy:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
      case .paste:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
        Clipboard.shared.paste()
      case .pasteWithoutFormatting:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item, removeFormatting: true)
        Clipboard.shared.paste()
      case .unknown:
        return
      }
    }

    Task {
      searchQuery = ""
    }
  }

  @MainActor
  func startPasteStack(selection: inout Selection<HistoryItemDecorator>, flags modifierFlags: NSEvent.ModifierFlags) {
    guard AppState.shared.multiSelectionEnabled else { return }
    guard let item = selection.first else { return }
    PasteStack.initializeIfNeeded()

    let stack = PasteStack(items: selection.items, modifierFlags: modifierFlags)
    pasteStack = stack

    logger.info("Initialising PasteStack with \(stack.items.count) items")
    logger.info("Copying \(item.item.title) from PasteStack")

    if modifierFlags.isEmpty {
      AppState.shared.popup.close()
      Clipboard.shared.copy(item.item, removeFormatting: Defaults[.removeFormattingByDefault])
    } else {
      switch HistoryItemAction(modifierFlags) {
      case .copy:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
      case .paste:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
      case .pasteWithoutFormatting:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item, removeFormatting: true)
        Clipboard.shared.paste()
      case .unknown:
        return
      }
    }

    Task {
      searchQuery = ""
    }
  }

  func handlePasteStack() {
    guard let stack = pasteStack else {
      return
    }

    guard let pasted = stack.items.first else {
      pasteStack = nil
      logger.info("PasteStack is empty")
      return
    }

    logger.info("PasteStack pasted \(pasted.item.title)")

    stack.items.removeFirst()

    guard let item = stack.items.first else {
      pasteStack = nil
      logger.info("PasteStack is empty")
      return
    }

    logger.info("Copying \(item.item.title) from PasteStack. \(stack.items.count) items remaining in stack.")

    Task {
      if stack.modifierFlags.isEmpty {
        Clipboard.shared.copy(item.item, removeFormatting: Defaults[.removeFormattingByDefault])
      } else {
        switch HistoryItemAction(stack.modifierFlags) {
        case .copy:
          Clipboard.shared.copy(item.item)
        case .paste:
          Clipboard.shared.copy(item.item)
        case .pasteWithoutFormatting:
          Clipboard.shared.copy(item.item, removeFormatting: true)
        case .unknown:
          return
        }
      }
    }
  }

  func interruptPasteStack() {
    guard pasteStack != nil else {
      return
    }
    logger.info("Interrupting PasteStack")
    pasteStack = nil
  }

  @MainActor
  func togglePin(_ item: HistoryItemDecorator?) {
    guard let item else { return }

    let wasPinned = item.isPinned
    pinManager.toggle(item)
    guard item.isPinned != wasPinned else { return }

    if wasPinned {
      insertUnpinned(item)
    } else {
      allUnpinnedItems.removeAll { $0 == item }
      CloudSyncManager.shared.handleItemPinned(item)
    }

    try? Storage.shared.context.save()
    searchQuery = ""
    filteredPinnedItems = allPinnedItems
    filteredUnpinnedItems = allUnpinnedItems
    updateUnpinnedShortcuts()
    if item.isUnpinned {
      AppState.shared.navigator.scrollTarget = item.id
    }
  }

  @MainActor
  func movePin(from source: IndexSet, to destination: Int) {
    guard searchQuery.isEmpty else { return }
    pinManager.move(from: source, to: destination)
  }

  @MainActor
  func updatePin(_ item: HistoryItem, to pin: String) {
    guard let itemDecorator = firstStoredItem(where: { $0.item.id == item.id }) else { return }

    let wasPinned = itemDecorator.isPinned
    pinManager.updatePin(of: itemDecorator, to: pin)
    if !wasPinned && itemDecorator.isPinned {
      allUnpinnedItems.removeAll { $0 == itemDecorator }
    }
    updateShortcuts()
  }

  @MainActor
  private func findSimilarItem(_ item: HistoryItem) -> HistoryItem? {
    if let duplicate = firstStoredItem(where: { $0.item != item && $0.item.supersedes(item) }) {
      return duplicate.item
    }

    return isModified(item)
  }

  private func isModified(_ item: HistoryItem) -> HistoryItem? {
    if let modified = item.modified, sessionLog.keys.contains(modified) {
      return sessionLog[modified]
    }

    return nil
  }

  private func updateSearchResults() {
    if searchQuery.isEmpty {
      for item in allPinnedItems {
        item.attributedTitle = nil
        item.matchedSnippet = nil
      }
      for item in allUnpinnedItems {
        item.attributedTitle = nil
        item.matchedSnippet = nil
      }
      filteredPinnedItems = allPinnedItems
      filteredUnpinnedItems = allUnpinnedItems
    } else {
      filteredPinnedItems = filteredItems(
        from: search.search(string: searchQuery, within: allPinnedItems)
      )
      filteredUnpinnedItems = filteredItems(
        from: search.search(string: searchQuery, within: allUnpinnedItems)
      )
    }

    updateUnpinnedShortcuts()
  }

  private func filteredItems(from results: [Search.SearchResult]) -> [HistoryItemDecorator] {
    results.map { result in
      let item = result.object
      item.highlight(searchQuery, result.ranges, matchedInBody: result.matchedInBody)

      return item
    }
  }

  private func firstStoredItem(
    where predicate: (HistoryItemDecorator) -> Bool
  ) -> HistoryItemDecorator? {
    allPinnedItems.first(where: predicate) ?? allUnpinnedItems.first(where: predicate)
  }

  private func insertUnpinned(_ item: HistoryItemDecorator) {
    let index = sorter.insertionIndex(for: item.item, in: allUnpinnedItems)
    allUnpinnedItems.insert(item, at: index)
  }

  private func updateShortcuts() {
    for item in pinManager.pinnedItems {
      if let pin = item.item.pin {
        item.shortcuts = KeyShortcut.create(character: pin)
      }
    }

    updateUnpinnedShortcuts()
  }

  @MainActor
  private func updateTitlesForSpecialSymbols() {
    for item in items where !item.hasImage {
      updateTitle(item: item, title: item.item.generateTitle())
    }
  }

  @MainActor
  private func updateTitle(item: HistoryItemDecorator, title: String) {
    item.title = title
    item.item.title = title
  }

  private func updateUnpinnedShortcuts() {
    var visibleRank = 0
    for item in unpinnedItems {
      guard item.isVisible else {
        if !item.shortcuts.isEmpty {
          item.shortcuts = []
        }
        continue
      }
      visibleRank += 1
      if visibleRank <= 9 {
        let newShortcuts = KeyShortcut.create(character: String(visibleRank))
        let unchanged = item.shortcuts.count == newShortcuts.count
          && zip(item.shortcuts, newShortcuts).allSatisfy {
            $0.key == $1.key && $0.modifierFlags == $1.modifierFlags
          }
        if !unchanged {
          item.shortcuts = newShortcuts
        }
      } else if !item.shortcuts.isEmpty {
        item.shortcuts = []
      }
    }
  }
}
