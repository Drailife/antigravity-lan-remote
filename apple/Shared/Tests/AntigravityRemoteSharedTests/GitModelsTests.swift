import Foundation
import Testing
@testable import AntigravityRemoteShared

@Test func gitLogAndCommitDetailRoundTrip() throws {
    let logJSON = Data("""
    {
      "isGitRepo": true,
      "repoRoot": "/Users/test/repo",
      "name": "repo",
      "branch": "main",
      "dirtyCount": 2,
      "commits": [
        {
          "hash": "abcdef1234567890",
          "shortHash": "abcdef1",
          "author": "xiaoDai",
          "date": "2026-12-25T08:28:55+08:00",
          "subject": "feat: add git history",
          "refs": ["HEAD -> main"]
        }
      ],
      "hasMore": true
    }
    """.utf8)

    let log = try BridgeCoding.decoder().decode(GitLogResponse.self, from: logJSON)
    #expect(log.isGitRepo == true)
    #expect(log.branch == "main")
    #expect(log.dirtyCount == 2)
    #expect(log.commits.count == 1)
    #expect(log.commits[0].id == "abcdef1234567890")
    #expect(log.hasMore == true)

    let detailJSON = Data("""
    {
      "hash": "abcdef1234567890",
      "shortHash": "abcdef1",
      "author": "xiaoDai",
      "date": "2026-12-25T08:28:55+08:00",
      "subject": "feat: add git history",
      "body": "Body line",
      "files": [
        { "path": "src/git.mjs", "additions": 42, "deletions": 3, "binary": false }
      ],
      "totalAdditions": 42,
      "totalDeletions": 3,
      "diff": "+hello",
      "diffTruncated": false
    }
    """.utf8)

    let detail = try BridgeCoding.decoder().decode(GitCommitDetail.self, from: detailJSON)
    #expect(detail.shortHash == "abcdef1")
    #expect(detail.files.count == 1)
    #expect(detail.files[0].additions == 42)
    #expect(detail.diffTruncated == false)
}
