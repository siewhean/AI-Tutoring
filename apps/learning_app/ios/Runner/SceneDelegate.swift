import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

}

/// The app's Flutter view controller. The toolbar sits along the top edge, where iOS holds
/// back touches to watch for a Notification Centre or Control Centre swipe. That held back
/// quick repeated taps, so fast Undo taps were lost (sh, 9 Dec: 10 taps undid 5 strokes).
/// Deferring the top edge gives taps there straight to the app; the system swipe from the top
/// then needs a second swipe while the notebook is open, as in other drawing apps.
class NotebookViewController: FlutterViewController {
  override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.top] }
}
