import ArgumentParser
import Foundation
import PhotoLibrarianCore

struct Model: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "model",
        abstract: "The model that finds photos by a description: whether it's there, and getting it.",
        discussion: """
            `photolib library find --shows "red bike in the snow"` needs a model that doesn't come \
            with the app: Google's SigLIP 2, in Fluid Inference's Core ML version, both under the \
            Apache 2.0 licence. It's 784 MB from Hugging Face, and only downloaded when asked for, \
            here or in the window. It runs on this Mac: no photo is sent anywhere.

                photolib model                                  # is it there?
                photolib model install                          # download it
                photolib model install --from ~/Downloads/siglip2
            """,
        subcommands: [Status.self, Install.self],
        defaultSubcommand: Status.self
    )

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Whether it's ready, missing, incomplete or on its way, where it goes, and where it comes from."
        )

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("model.status", NoParams(), as: ModelStatusResult.self, text: Text.model)
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Download the model from Hugging Face, or copy it from a folder, and start using it.",
            discussion: """
                Each file is checked against the size and SHA-256 the app knows it by, and the model \
                is put in place only once all of it is right. Stopped halfway, it goes on from there \
                the next time. It needs room for about twice the model's size, since Core ML makes a \
                form of its own. Once it's there the app starts looking at the photos with it, \
                without being restarted; `photolib library` says how far that is. With the model \
                there already, it does nothing.

                --from takes a folder with the files laid out as on the model's page (`photolib \
                model` gives its address). That folder is only read.
                """
        )

        @Option(help: ArgumentHelp("Copy it from this folder instead of downloading it.", valueName: "folder"))
        var from: String?

        @Flag(help: "Return the job at once instead of following it.")
        var noWait = false

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.runJob(
                "model.install", ModelInstallParams(from: from.map(Parse.path)), as: ModelInstallResult.self,
                noWait: noWait, text: Text.modelInstalled
            )
        }
    }
}

extension Text {
    static func model(_ model: ModelStatusResult) -> String {
        var state: String
        switch model.state {
        case "ready": state = model.inUse ? "ready" : "there, but not in use"
        case "missing": state = "missing"
        case "incomplete": state = "incomplete: missing, or not the right size, \((model.wrongFiles ?? []).joined(separator: ", "))"
        default: state = model.progress.map(ProgressPrinter.describe) ?? "\(model.state), just started"
        }
        if ["missing", "incomplete"].contains(model.state) {
            if let error = model.error { state += ". The last try failed: \(error)" }
            state += "\n`photolib model install` "
            state += model.partialBytes > 0
                ? "goes on with the download (\(Format.bytes(model.partialBytes)) of \(Format.bytes(model.bytes)) is there)"
                : "downloads it"
        }
        return """
            \(model.name), \(Format.bytes(model.bytes)): \(state)
            Folder: \(model.folder)
            From:   \(model.source)
            """
    }

    static func modelInstalled(_ result: ModelInstallResult) -> String {
        guard !result.alreadyThere else { return "The model is there already: \(result.model.folder)" }
        var out = "The model is in place: \(result.model.folder)\nThe app looks at the photos with it now; `photolib library` says how far that is."
        if let aside = result.setAside { out += "\nThe incomplete folder that was there is now \(aside)" }
        return out
    }
}
