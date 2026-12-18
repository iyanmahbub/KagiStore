// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage
import SwiftData
import SwiftUI

struct CuratedRepositoryCatalog: Decodable {
    let repos: [CuratedRepository]
}
struct CuratedRepository: Decodable {
    let name: String
    let url: String
    let pinned: Bool
    let verifiedOfficial: Bool?
    let requiresReview: Bool?
    let warning: String?
}
