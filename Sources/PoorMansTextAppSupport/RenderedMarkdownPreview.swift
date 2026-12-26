import PoorMansTextPreview

// Der macOS-Viewer und die Windows-CLI verwenden denselben passiven Renderer.
public typealias PreviewAnchor = PoorMansTextPreview.PreviewAnchor
public typealias RenderedMarkdownPreview = PoorMansTextPreview.RenderedMarkdownPreview
extension PreviewAssets: PreviewImageResolver {}
