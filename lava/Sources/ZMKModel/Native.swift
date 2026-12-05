#if !os(WASI)
/// Built natively — by `swift test`, which builds every target — the model
/// has nothing to do: it runs inside LavaEditor, built with `build.sh`.
@main
enum NativeBuild {
    static func main() {
        print("ZMKModel runs inside LavaEditor: build it with lava/build.sh.")
    }
}
#endif
