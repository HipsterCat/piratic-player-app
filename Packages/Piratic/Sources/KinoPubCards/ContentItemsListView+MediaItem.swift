//
//  ContentItemsListView+MediaItem.swift
//  KinoPubCards
//
//  The listing page over kino.pub titles.
//

import KinoPubBackend
import PiraticUI
import SwiftUI

public extension ContentItemsListView where Item == MediaItem {
  /// `rowCard`: for a page that holds richer cards than `MediaCard.listRow` (a TMDB-only
  /// list: its scores live on the card, not on the stand-in item).
  init(items: Binding<[MediaItem]>,
       onLoadMoreContent: @escaping (MediaItem) -> Void,
       navigationLinkProvider: @escaping (MediaItem) -> any Hashable,
       contextMenuProvider: ((MediaItem) -> [MediaCardContextEntry])? = nil,
       showsSkeleton: Bool = false,
       emptyMessage: LocalizedStringKey? = nil,
       emptyAction: (title: LocalizedStringKey, action: () -> Void)? = nil,
       pagination: PaginationState = .idle,
       onRetryPagination: (() -> Void)? = nil,
       footer: Text? = nil,
       rowCard: ((MediaItem) -> MediaCard)? = nil,
       @ViewBuilder header: () -> Header) {
    self.init(items: items,
              card: { MediaCard($0) },
              rowCard: rowCard ?? { .listRow($0) },
              onLoadMoreContent: onLoadMoreContent,
              navigationLinkProvider: navigationLinkProvider,
              contextMenuProvider: contextMenuProvider,
              showsSkeleton: showsSkeleton,
              emptyMessage: emptyMessage,
              emptyAction: emptyAction,
              pagination: pagination,
              onRetryPagination: onRetryPagination,
              footer: footer,
              header: header)
  }
}

public extension ContentItemsListView where Item == MediaItem, Header == EmptyView {
  init(items: Binding<[MediaItem]>,
       onLoadMoreContent: @escaping (MediaItem) -> Void,
       navigationLinkProvider: @escaping (MediaItem) -> any Hashable,
       contextMenuProvider: ((MediaItem) -> [MediaCardContextEntry])? = nil,
       showsSkeleton: Bool = false,
       emptyMessage: LocalizedStringKey? = nil,
       emptyAction: (title: LocalizedStringKey, action: () -> Void)? = nil,
       pagination: PaginationState = .idle,
       onRetryPagination: (() -> Void)? = nil) {
    self.init(items: items,
              onLoadMoreContent: onLoadMoreContent,
              navigationLinkProvider: navigationLinkProvider,
              contextMenuProvider: contextMenuProvider,
              showsSkeleton: showsSkeleton,
              emptyMessage: emptyMessage,
              emptyAction: emptyAction,
              pagination: pagination,
              onRetryPagination: onRetryPagination,
              header: { EmptyView() })
  }
}
