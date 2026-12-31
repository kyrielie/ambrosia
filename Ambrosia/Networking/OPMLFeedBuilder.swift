import AmbrosiaShared
import Foundation

enum OPMLFeedBuilder {
    static func buildOPML(
        collections: [CollectionRow],
        dailyEnabled: Bool,
        searchSnapshot: CurrentSearchSnapshot?,
        baseURL: String,
        feedExtension: String = "xml",
        querySuffix: String = ""
    ) -> String {
        let now = DateFormatters.iso8601String(from: Date())

        var outlines = collections.map { col in
            """
            <outline type="rss"
                     text="\(xmlEscape(col.name))"
                     title="\(xmlEscape(col.name))"
                     xmlUrl="\(xmlEscape("\(baseURL)/feed/collection/\(col.id).\(feedExtension)\(querySuffix)"))"/>
            """
        }

        if dailyEnabled {
            outlines.append("""
            <outline type="rss"
                     text="Daily Story"
                     title="Daily Story"
                     xmlUrl="\(xmlEscape("\(baseURL)/feed/random-daily.\(feedExtension)\(querySuffix)"))"/>
            """)
        }

        if let snapshot = searchSnapshot {
            outlines.append("""
            <outline type="rss"
                     text="\(xmlEscape("Search: \(snapshot.label)"))"
                     title="\(xmlEscape("Search: \(snapshot.label)"))"
                     xmlUrl="\(xmlEscape("\(baseURL)/feed/search.\(feedExtension)\(querySuffix)"))"/>
            """)
        }

        let body = outlines.isEmpty
            ? "<!-- No collections or search snapshot to export. -->"
            : outlines.joined(separator: "\n    ")

        let docsText = "Feed URLs are tied to this Mac's current local network address and may break if the address "
            + "changes or the server restarts. Re-export from Ambrosia to get updated URLs."
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head>
            <title>Ambrosia Library Feeds</title>
            <dateCreated>\(now)</dateCreated>
            <docs>\(docsText)</docs>
          </head>
          <body>
            \(body)
          </body>
        </opml>
        """
    }
}
