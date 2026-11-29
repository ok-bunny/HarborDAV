import Foundation
import WebKit

@MainActor
extension Page {
    // Give WebKit local URLs via its native open-panel delegate so folder entries
    // carry the actual webkitRelativePath synthesized by the browser.
    private func select(_ urls: [URL], directory: Bool) async throws {
        try await observeTransfer()
        pickerChoice = (urls, directory)
        pickerError = nil
        let selector = directory ? "#hd-directory-input" : "#hd-files-input"
        _ = try await evaluate("document.querySelector('\(selector)').click(); 'requested'")
        try await waitUntil("native file selection") { self.pickerChoice == nil }
        if let pickerError { throw BrowserFailure(pickerError) }
    }

    private func observeTransfer() async throws {
        _ = try await evaluate("""
            (() => {
                window.uploadObserver?.disconnect();
                window.uploadTrace = [];
                const record = () => {
                    const state = document.querySelector('#hd-transfer')?.dataset.state;
                    const bar = document.querySelector('#hd-progress');
                    if (state && bar) {
                        const value = [state, bar.value, bar.max, bar.dataset.loaded, bar.dataset.total].join(':');
                        if (window.uploadTrace.at(-1) !== value) window.uploadTrace.push(value);
                    }
                };
                window.uploadObserver = new MutationObserver(record);
                window.uploadObserver.observe(document.body, {subtree:true, attributes:true, childList:true});
                return 'observing';
            })()
            """)
    }

    private func expectTransfer(_ expected: String) async throws {
        try await waitUntil("upload batch: \(expected)") {
            let result = try await self.evaluate("""
                (() => {
                    const state = document.querySelector('#hd-transfer')?.dataset.state;
                    const busy = document.querySelector('#hd-tools button').disabled;
                    if (busy || !window.uploadTrace.some(v => /^(scanning|uploading):/.test(v)) ||
                        !['complete','partial','error'].includes(state)) return 'busy';
                    return state + '|' + document.querySelector('#hd-status').innerText;
                })()
                """)
            if result == "busy" { return false }
            guard result.hasPrefix(expected + "|") else { throw BrowserFailure("Unexpected batch result: " + result) }
            return true
        }
        if expected == "complete" {
            guard try await evaluate("""
                String(document.querySelector('#hd-progress').value === 100 &&
                       document.querySelector('#hd-progress-label').textContent.includes('100%'))
                """) == "true" else { throw BrowserFailure("Confirmed upload did not reach 100%.") }
        }
    }

    private func answerOverwrite(_ accept: Bool, name: String, inspect: () throws -> Void = {}) async throws {
        do {
            try await waitUntil("overwrite confirmation: " + name) { self.confirmAnswer != nil }
        } catch {
            let status = try await evaluate("document.querySelector('#hd-status').textContent + ' | ' + window.uploadTrace.join(',')")
            throw BrowserFailure(error.localizedDescription + " • " + status)
        }
        let reply = confirmAnswer!
        confirmAnswer = nil
        defer { reply(accept) }
        guard confirmMessage?.contains(name) == true else {
            throw BrowserFailure("Unexpected confirmation: " + (confirmMessage ?? ""))
        }
        try inspect()
    }

    // A WK file picker does not return empty directories. Exercise the legacy
    // drop API's multiple readEntries batches with real WebKit File objects
    // and the same HTTP server used for native selection.
    private func dropTree(_ root: URL) async throws {
        try await observeTransfer()
        _ = try await evaluate("""
            (() => {
                const file = new File(['second reader batch'], '迟到 #%.txt');
                const fileEntry = { name:file.name, isFile:true, file:resolve => resolve(file) };
                const directory = (name, groups) => ({name, isDirectory:true, createReader() {
                    let i = 0;
                    return {readEntries:resolve => resolve(groups[i++] || [])};
                }});
                const tree = directory('拖入文件夹', [[directory('空目录', [])], [fileEntry]]);
                const data = { types:['Files'], files:[], items:[{
                    kind:'file', getAsFile:() => null, webkitGetAsEntry:() => tree
                }]};
                const event = new Event('drop', {bubbles:true, cancelable:true});
                Object.defineProperty(event, 'dataTransfer', {value:data});
                document.querySelector('main').dispatchEvent(event);
                return 'dropped';
            })()
            """, in: .page)
        try await expectTransfer("complete")
        let base = root.appendingPathComponent("拖入文件夹")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: base.appendingPathComponent("空目录").path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              try String(contentsOf: base.appendingPathComponent("迟到 #%.txt"), encoding: .utf8) == "second reader batch" else {
            throw BrowserFailure("Dropped empty directory or subsequent reader batch missing.")
        }
    }

    func checkUploads(root: URL, client: URL) async throws {
        let fm = FileManager.default
        func put(_ data: Data, _ destination: URL) throws {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination)
        }
        func verify(_ expected: Data, _ destination: URL) throws {
            guard try Data(contentsOf: destination) == expected else {
                throw BrowserFailure("Wrong uploaded contents: " + destination.lastPathComponent)
            }
        }

        let folder = client.appendingPathComponent("相册 #2026 +%")
        let relative = "季 1 & 特辑/第二层/片单 #%+?.txt"
        let copied = root.appendingPathComponent(folder.lastPathComponent)
        let sample = Data("WebKit folder upload • 原样".utf8)
        try put(sample, folder.appendingPathComponent(relative))
        try put(Data(), folder.appendingPathComponent("空文件.dat"))
        let retained = Data("already here".utf8)
        try put(retained, copied.appendingPathComponent("季 1 & 特辑/旧文件.txt"))
        try await select([folder], directory: true)
        try await expectTransfer("complete")
        try verify(sample, copied.appendingPathComponent(relative))
        try verify(Data(), copied.appendingPathComponent("空文件.dat"))
        try verify(retained, copied.appendingPathComponent("季 1 & 特辑/旧文件.txt"))
        let listed = try await evaluate("""
            String([...document.querySelectorAll('table td a')].some(a => a.textContent.trim() === '相册 #2026 +%'))
            """)
        guard listed == "true" else { throw BrowserFailure("Uploaded folder did not appear after refresh.") }

        let first = client.appendingPathComponent("01-网页 #上传.bin")
        let second = client.appendingPathComponent("02-现有文件.bin")
        let firstBytes = Data(repeating: 0x61, count: 64 * 1024)
        let secondBytes = Data(repeating: 0x72, count: 192 * 1024)
        let destFirst = root.appendingPathComponent(first.lastPathComponent)
        let destSecond = root.appendingPathComponent(second.lastPathComponent)
        try put(firstBytes, first)
        try put(secondBytes, second)
        try put(retained, destSecond)
        try await select([first, second], directory: false)
        // Hold the native confirmation UI while checking the real server disk.
        // One PUT has succeeded, the other has not been authorized yet.
        try await answerOverwrite(false, name: second.lastPathComponent) {
            try verify(firstBytes, destFirst)
            try verify(retained, destSecond)
        }
        try await expectTransfer("partial")
        try verify(retained, destSecond)
        let trace = try await evaluate("window.uploadTrace.join(',')")
        guard trace.contains("uploading:25:100:65536:262144") && !trace.contains("complete:") else {
            throw BrowserFailure("Byte progress for 64/256 KiB or conflict state is wrong: " + trace)
        }
        try await select([second], directory: false)
        try await answerOverwrite(true, name: second.lastPathComponent)
        try await expectTransfer("complete")
        try verify(secondBytes, destSecond)

        // Someone else edits the target while this client is deciding whether
        // to overwrite. The saved ETag must protect their newer contents.
        let concurrent = Data("concurrent update after HEAD".utf8)
        try await select([second], directory: false)
        try await answerOverwrite(true, name: second.lastPathComponent) { try put(concurrent, destSecond) }
        try await expectTransfer("error")
        try verify(concurrent, destSecond)

        let zero = client.appendingPathComponent("仅零字节.txt")
        try put(Data(), zero)
        try await select([zero], directory: false)
        try await expectTransfer("complete")
        try verify(Data(), root.appendingPathComponent(zero.lastPathComponent))

        let conflict = client.appendingPathComponent("部分上传")
        let target = root.appendingPathComponent(conflict.lastPathComponent)
        try put(sample, conflict.appendingPathComponent("目录冲突/内部.txt"))
        try put(sample, conflict.appendingPathComponent("仍可上传.txt"))
        try put(retained, target.appendingPathComponent("目录冲突"))
        try await select([conflict], directory: true)
        try await expectTransfer("partial")
        try verify(retained, target.appendingPathComponent("目录冲突"))
        try verify(sample, target.appendingPathComponent("仍可上传.txt"))
        guard try await evaluate("document.querySelector('#hd-status').textContent").contains("目录冲突") else {
            throw BrowserFailure("Failed relative path was not reported.")
        }
        try await dropTree(root)
        try await verifyRoot("after in-place upload refresh", scripting: true)
        print("PASS  Native WebKit directory and multiple-file selection, nested paths, merge, empty files, byte progress and conflicts")
    }
}
