import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/tokens.dart';
import 'pdf_importer.dart';
import 'pdf_safety.dart';

/// Modal sheet for previewing a local PDF worksheet, picking a page, dragging a
/// crop box (or choosing presets), and rasterizing to a flat PNG background (N03).
class PdfCropSheet extends StatefulWidget {
  const PdfCropSheet({
    super.key,
    required this.pdf,
    required this.importer,
    required this.onImport,
    required this.onCancel,
  });

  final PickedPdf pdf;
  final PdfImporter importer;
  final void Function(Uint8List pngBytes) onImport;
  final VoidCallback onCancel;

  @override
  State<PdfCropSheet> createState() => _PdfCropSheetState();
}

class _PdfCropSheetState extends State<PdfCropSheet> {
  int _pageIndex = 0;
  NormalizedCropRect _crop = NormalizedCropRect.full;
  Uint8List? _preview;
  String? _error;
  bool _loading = true;
  bool _importing = false;
  Offset? _dragStart;

  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  Future<void> _loadPreview() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final png = await widget.importer.renderPage(
        path: widget.pdf.path,
        pageIndex: _pageIndex,
        maxPixels: 1024,
      );
      if (!mounted) return;
      setState(() {
        _preview = png;
        _loading = false;
      });
    } on PdfImportException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _error = 'Could not preview this PDF page.';
        _loading = false;
      });
    }
  }

  Future<void> _importSelected() async {
    if (_importing) return;
    setState(() {
      _importing = true;
      _error = null;
    });
    try {
      final png = await widget.importer.renderPage(
        path: widget.pdf.path,
        pageIndex: _pageIndex,
        maxPixels: PdfThreatPolicy.maxRenderPixels,
        crop: _crop,
      );
      if (!mounted) return;
      widget.onImport(png);
    } on PdfImportException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _importing = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _error = 'Could not import this PDF crop.';
        _importing = false;
      });
    }
  }

  void _updateDrag(Offset start, Offset current, Size boxSize) {
    if (boxSize.width <= 0 || boxSize.height <= 0) return;
    final x0 = math.min(start.dx, current.dx).clamp(0.0, boxSize.width);
    final y0 = math.min(start.dy, current.dy).clamp(0.0, boxSize.height);
    final x1 = math.max(start.dx, current.dx).clamp(0.0, boxSize.width);
    final y1 = math.max(start.dy, current.dy).clamp(0.0, boxSize.height);
    if ((x1 - x0) < 12 || (y1 - y0) < 12) return;
    setState(() {
      _crop = NormalizedCropRect(
        x: x0 / boxSize.width,
        y: y0 / boxSize.height,
        w: (x1 - x0) / boxSize.width,
        h: (y1 - y0) / boxSize.height,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final body = CupertinoTheme.of(context).textTheme.textStyle;
    final pageCount = widget.pdf.pageCount;
    return CupertinoPopupSurface(
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(Tokens.gapL),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.pdf.title,
                style: body.copyWith(fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: Tokens.gap),
              if (pageCount > 1)
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: Tokens.gap,
                  children: [
                    CupertinoButton(
                      minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                      onPressed: _pageIndex > 0 && !_loading
                          ? () {
                              _pageIndex--;
                              _crop = NormalizedCropRect.full;
                              _loadPreview();
                            }
                          : null,
                      child: const Text('Previous'),
                    ),
                    Text('Page ${_pageIndex + 1} of $pageCount', style: body),
                    CupertinoButton(
                      minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                      onPressed: _pageIndex + 1 < pageCount && !_loading
                          ? () {
                              _pageIndex++;
                              _crop = NormalizedCropRect.full;
                              _loadPreview();
                            }
                          : null,
                      child: const Text('Next'),
                    ),
                  ],
                ),
              const SizedBox(height: Tokens.gap),
              Wrap(
                spacing: Tokens.gap,
                runSpacing: Tokens.gap,
                children: [
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: () => setState(() => _crop = NormalizedCropRect.full),
                    child: const Text('Full Page'),
                  ),
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: () => setState(() => _crop = NormalizedCropRect.topHalf),
                    child: const Text('Top Half'),
                  ),
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: () => setState(() => _crop = NormalizedCropRect.bottomHalf),
                    child: const Text('Bottom Half'),
                  ),
                ],
              ),
              const SizedBox(height: Tokens.gap),
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 380),
                  child: _loading
                      ? const Center(child: CupertinoActivityIndicator())
                      : _error != null
                          ? Center(child: Text(_error!, style: body))
                          : Center(
                              child: AspectRatio(
                                aspectRatio: 0.75,
                                child: LayoutBuilder(
                                  builder: (context, box) => GestureDetector(
                                    onPanStart: (d) => _dragStart = d.localPosition,
                                    onPanUpdate: (d) {
                                      if (_dragStart != null) _updateDrag(_dragStart!, d.localPosition, box.biggest);
                                    },
                                    onPanEnd: (_) => _dragStart = null,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        if (_preview != null) Image.memory(_preview!, fit: BoxFit.fill),
                                        CustomPaint(painter: _CropOverlayPainter(_crop)),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                ),
              ),
              const SizedBox(height: Tokens.gapL),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: Tokens.gap,
                runSpacing: Tokens.gap,
                children: [
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    onPressed: _importing ? null : widget.onCancel,
                    child: const Text('Cancel'),
                  ),
                  CupertinoButton.filled(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    onPressed: (_loading || _importing || _error != null) ? null : _importSelected,
                    child: Text(_importing ? 'Importing...' : 'Import to Page'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  _CropOverlayPainter(this.crop);
  final NormalizedCropRect crop;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      crop.x * size.width,
      crop.y * size.height,
      crop.w * size.width,
      crop.h * size.height,
    );
    final border = Paint()
      ..color = const Color(0xFF3634A3)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(rect, border);
  }

  @override
  bool shouldRepaint(_CropOverlayPainter old) => old.crop != crop;
}
