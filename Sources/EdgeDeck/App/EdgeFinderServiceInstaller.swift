import Foundation

/// Installs and keeps up to date the macOS Finder context-menu Service
/// (`~/Library/Services/发送到 EdgeDeck 工作台.workflow`) so users can right-click
/// any file, local HTML workbench, folder, or app in Finder and send it directly
/// to the current EdgeDeck Workspace Dock.
public enum EdgeFinderServiceInstaller {
    public static let serviceMenuTitle = "发送到 EdgeDeck 工作台"
    public static let workflowBundleName = "\(serviceMenuTitle).workflow"
    private static let workflowVersionMarker = "edgedeck-finder-service-v2"

    public static var defaultServicesDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Services", isDirectory: true)
    }

    public static func workflowURL(in servicesDirectory: URL = defaultServicesDirectoryURL) -> URL {
        servicesDirectory.appendingPathComponent(workflowBundleName, isDirectory: true)
    }

    public static var infoPlistXML: String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>NSServices</key>
        \t<array>
        \t\t<dict>
        \t\t\t<key>NSMenuItem</key>
        \t\t\t<dict>
        \t\t\t\t<key>default</key>
        \t\t\t\t<string>\(serviceMenuTitle)</string>
        \t\t\t</dict>
        \t\t\t<key>NSMessage</key>
        \t\t\t<string>runWorkflowAsService</string>
        \t\t\t<key>NSRequiredContext</key>
        \t\t\t<dict>
        \t\t\t\t<key>NSApplicationIdentifier</key>
        \t\t\t\t<string>com.apple.finder</string>
        \t\t\t</dict>
        \t\t\t<key>NSSendFileTypes</key>
        \t\t\t<array>
        \t\t\t\t<string>public.item</string>
        \t\t\t</array>
        \t\t</dict>
        \t</array>
        </dict>
        </plist>
        """
    }

    public static var shellCommandString: String {
        """
        # \(workflowVersionMarker)
        for f in "$@"; do
          [[ -z "$f" ]] &amp;&amp; continue
          encoded=$(/usr/bin/python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$f")
          [[ -z "$encoded" ]] &amp;&amp; continue
          /usr/bin/open -g "edgedeck://workbench/pin?path=${encoded}"
        done
        """
    }

    public static var documentWflowXML: String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>AMApplicationBuild</key>
        \t<string>528</string>
        \t<key>AMApplicationVersion</key>
        \t<string>2.10</string>
        \t<key>AMDocumentVersion</key>
        \t<string>2</string>
        \t<key>actions</key>
        \t<array>
        \t\t<dict>
        \t\t\t<key>action</key>
        \t\t\t<dict>
        \t\t\t\t<key>AMAccepts</key>
        \t\t\t\t<dict>
        \t\t\t\t\t<key>Container</key>
        \t\t\t\t\t<string>List</string>
        \t\t\t\t\t<key>Optional</key>
        \t\t\t\t\t<false/>
        \t\t\t\t\t<key>Types</key>
        \t\t\t\t\t<array>
        \t\t\t\t\t\t<string>com.apple.cocoa.path</string>
        \t\t\t\t\t</array>
        \t\t\t\t</dict>
        \t\t\t\t<key>AMActionVersion</key>
        \t\t\t\t<string>2.0.3</string>
        \t\t\t\t<key>AMApplication</key>
        \t\t\t\t<array>
        \t\t\t\t\t<string>Automator</string>
        \t\t\t\t</array>
        \t\t\t\t<key>AMParameterProperties</key>
        \t\t\t\t<dict>
        \t\t\t\t\t<key>COMMAND_STRING</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t\t<key>CheckedForUserDefaultShell</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t\t<key>inputMethod</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t\t<key>shell</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t\t<key>source</key>
        \t\t\t\t\t<dict/>
        \t\t\t\t</dict>
        \t\t\t\t<key>AMProvides</key>
        \t\t\t\t<dict>
        \t\t\t\t\t<key>Container</key>
        \t\t\t\t\t<string>List</string>
        \t\t\t\t\t<key>Types</key>
        \t\t\t\t\t<array>
        \t\t\t\t\t\t<string>com.apple.cocoa.string</string>
        \t\t\t\t\t</array>
        \t\t\t\t</dict>
        \t\t\t\t<key>ActionBundlePath</key>
        \t\t\t\t<string>/System/Library/Automator/Run Shell Script.action</string>
        \t\t\t\t<key>ActionName</key>
        \t\t\t\t<string>Run Shell Script</string>
        \t\t\t\t<key>ActionParameters</key>
        \t\t\t\t<dict>
        \t\t\t\t\t<key>COMMAND_STRING</key>
        \t\t\t\t\t<string>\(shellCommandString)</string>
        \t\t\t\t\t<key>CheckedForUserDefaultShell</key>
        \t\t\t\t\t<true/>
        \t\t\t\t\t<key>inputMethod</key>
        \t\t\t\t\t<integer>1</integer>
        \t\t\t\t\t<key>shell</key>
        \t\t\t\t\t<string>/bin/zsh</string>
        \t\t\t\t\t<key>source</key>
        \t\t\t\t\t<string></string>
        \t\t\t\t</dict>
        \t\t\t\t<key>BundleIdentifier</key>
        \t\t\t\t<string>com.apple.RunShellScript</string>
        \t\t\t\t<key>CFBundleVersion</key>
        \t\t\t\t<string>2.0.3</string>
        \t\t\t\t<key>CanShowSelectedItemsWhenRun</key>
        \t\t\t\t<false/>
        \t\t\t\t<key>CanShowWhenRun</key>
        \t\t\t\t<true/>
        \t\t\t\t<key>Category</key>
        \t\t\t\t<array>
        \t\t\t\t\t<string>AMCategoryUtilities</string>
        \t\t\t\t</array>
        \t\t\t\t<key>Class Name</key>
        \t\t\t\t<string>RunShellScriptAction</string>
        \t\t\t\t<key>InputUUID</key>
        \t\t\t\t<string>9B24E7F1-4D2C-4E91-9A3B-12C5D8E0F401</string>
        \t\t\t\t<key>Keywords</key>
        \t\t\t\t<array>
        \t\t\t\t\t<string>Shell</string>
        \t\t\t\t\t<string>Script</string>
        \t\t\t\t\t<string>Command</string>
        \t\t\t\t\t<string>Run</string>
        \t\t\t\t\t<string>Unix</string>
        \t\t\t\t</array>
        \t\t\t\t<key>OutputUUID</key>
        \t\t\t\t<string>9B24E7F1-4D2C-4E91-9A3B-12C5D8E0F402</string>
        \t\t\t\t<key>UUID</key>
        \t\t\t\t<string>9B24E7F1-4D2C-4E91-9A3B-12C5D8E0F403</string>
        \t\t\t\t<key>UnlocalizedApplications</key>
        \t\t\t\t<array>
        \t\t\t\t\t<string>Automator</string>
        \t\t\t\t</array>
        \t\t\t\t<key>isViewVisible</key>
        \t\t\t\t<integer>1</integer>
        \t\t\t\t<key>location</key>
        \t\t\t\t<string>309.000000:253.000000</string>
        \t\t\t\t<key>nibPath</key>
        \t\t\t\t<string>/System/Library/Automator/Run Shell Script.action/Contents/Resources/main.nib</string>
        \t\t\t</dict>
        \t\t\t<key>isViewVisible</key>
        \t\t\t<integer>1</integer>
        \t\t</dict>
        \t</array>
        \t<key>connectors</key>
        \t<dict/>
        \t<key>workflowMetaData</key>
        \t<dict>
        \t\t<key>applicationBundleIDsByPath</key>
        \t\t<dict/>
        \t\t<key>applicationPaths</key>
        \t\t<array/>
        \t\t<key>inputTypeIdentifier</key>
        \t\t<string>com.apple.Automator.fileSystemObject</string>
        \t\t<key>outputTypeIdentifier</key>
        \t\t<string>com.apple.Automator.nothing</string>
        \t\t<key>presentationMode</key>
        \t\t<integer>11</integer>
        \t\t<key>processesInput</key>
        \t\t<integer>0</integer>
        \t\t<key>serviceApplicationBundleID</key>
        \t\t<string>com.apple.finder</string>
        \t\t<key>serviceApplicationPath</key>
        \t\t<string>/System/Library/CoreServices/Finder.app</string>
        \t\t<key>serviceInputTypeIdentifier</key>
        \t\t<string>com.apple.Automator.fileSystemObject</string>
        \t\t<key>serviceOutputTypeIdentifier</key>
        \t\t<string>com.apple.Automator.nothing</string>
        \t\t<key>serviceProcessesInput</key>
        \t\t<integer>0</integer>
        \t\t<key>systemImageName</key>
        \t\t<string>NSActionTemplate</string>
        \t\t<key>useAutomaticInputType</key>
        \t\t<integer>0</integer>
        \t\t<key>workflowTypeIdentifier</key>
        \t\t<string>com.apple.Automator.servicesMenu</string>
        \t</dict>
        </dict>
        </plist>
        """
    }

    @discardableResult
    public static func installIfNeeded(
        in servicesDirectory: URL = defaultServicesDirectoryURL,
        refreshPasteboardServer: Bool = true
    ) -> Bool {
        let fm = FileManager.default
        let bundleURL = workflowURL(in: servicesDirectory)
        let contentsURL = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let infoURL = contentsURL.appendingPathComponent("Info.plist")
        let wflowURL = contentsURL.appendingPathComponent("document.wflow")

        if let existing = try? String(contentsOf: wflowURL, encoding: .utf8),
           existing.contains(workflowVersionMarker),
           fm.fileExists(atPath: infoURL.path) {
            return false
        }

        do {
            try fm.createDirectory(at: contentsURL, withIntermediateDirectories: true)
            try infoPlistXML.write(to: infoURL, atomically: true, encoding: .utf8)
            try documentWflowXML.write(to: wflowURL, atomically: true, encoding: .utf8)
            if refreshPasteboardServer {
                refreshServicesMenuAsync()
            }
            return true
        } catch {
            return false
        }
    }

    private static func refreshServicesMenuAsync() {
        let pbsPath = "/System/Library/CoreServices/pbs"
        guard FileManager.default.isExecutableFile(atPath: pbsPath) else { return }
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: pbsPath)
            proc.arguments = ["-update"]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()
        }
    }
}
