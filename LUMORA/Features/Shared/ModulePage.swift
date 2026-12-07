//
//  ModulePage.swift
//  LUMORA
//
//  Standard page container for every module: scrollable, padded, constrained to
//  a comfortable reading width, with a native window background.
//

import SwiftUI

struct ModulePage<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                content
            }
            .padding(Metrics.pagePadding)
            .frame(maxWidth: Metrics.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(PageBackground())
        .scrollContentBackground(.hidden)
    }
}
