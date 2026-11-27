"""Capture only the composited surface of an identified Wine WoW window."""
from contextlib import closing
import os
from pathlib import Path
import time

from PIL import Image

from game_files import MAX_PIXELS, utc_time


WOW_TITLES = {"world of warcraft", "world of warcraft: forever", "魔兽世界", "魔獸世界",
              "魔兽世界：无限", "魔獸世界：無限"}
WOW_CLASSES = {"wow", "wow.exe", "wowclassic", "wowclassic.exe"}
# python-xlib assembles a reply by repeatedly copying previously received bytes.
_IMAGE_REPLY_BYTES = 1 << 20


def _is_game_window(window, atoms):
    from Xlib import X, Xatom

    prop = window.get_full_property(atoms["_NET_WM_NAME"], X.AnyPropertyType)
    title = prop.value.decode("utf-8", "replace") if prop and isinstance(prop.value, bytes) else window.get_wm_name()
    if str(title).strip().casefold() not in WOW_TITLES or window.get_attributes().map_state != X.IsViewable:
        return False
    if any(value.casefold() in WOW_CLASSES for value in window.get_wm_class() or ()):
        return True
    # Proton can publish a generic WM_CLASS ("steam_app_default") for every game.
    pid = window.get_full_property(atoms["_NET_WM_PID"], Xatom.CARDINAL)
    if pid is None or len(pid.value) != 1:
        return False
    proc = Path("/proc") / str(int(pid.value[0]))
    try:
        if (proc / "comm").read_text(encoding="utf-8", errors="replace").strip().casefold() in WOW_CLASSES:
            return True
        args = [arg for arg in (proc / "cmdline").read_bytes().decode("utf-8", "replace").split("\0") if arg]
    except OSError:
        return False
    for i, arg in enumerate(args):
        base = os.path.basename(arg.replace("\\", "/")).casefold()
        if (i == 0 or base.endswith(".exe")) and base in WOW_CLASSES:
            return True
    return False


def _find_window(connection, atoms, watch):
    from Xlib import X, Xatom, error

    root = connection.screen().root
    chosen = os.environ.get("WOW_WINDOW_ID")
    if chosen:
        try:
            window_id = int(chosen, 0)
        except ValueError as exc:
            raise ValueError("WOW_WINDOW_ID 必须是有效的窗口编号（例如 0x123456）。") from exc
        if not 0 < window_id < (1 << 32):
            raise ValueError("WOW_WINDOW_ID 必须是有效的窗口编号（例如 0x123456）。")
        candidates = [connection.create_resource_object("window", window_id)]
    else:
        listed = root.get_full_property(atoms["_NET_CLIENT_LIST"], Xatom.WINDOW)
        candidates = ([connection.create_resource_object("window", wid) for wid in listed.value]
                      if listed is not None else root.query_tree().children)
    matches = []
    for window in candidates:
        try:
            if _is_game_window(window, atoms):
                if watch:
                    window.change_attributes(event_mask=X.PropertyChangeMask | X.StructureNotifyMask,
                                             onerror=error.CatchError(error.BadWindow))
                matches.append(window)
        except error.BadWindow:
            continue
    if not matches:
        raise ValueError("此显示器上没有找到可见的魔兽窗口。检查 WOW_DISPLAY，或用 source=saved 读取游戏截图。")
    if len(matches) > 1:
        ids = ", ".join(hex(window.id) for window in matches)
        raise ValueError(f"有多个可见的魔兽窗口。请在 harness 配置中用 WOW_WINDOW_ID 选择一个（{ids}）。")
    return matches[0]


def _read_surface(connection, window, box=None, visual_id=None):
    from Xlib import X, error

    check = error.CatchError()
    pixmap = window.composite_name_window_pixmap(onerror=check)
    connection.sync()
    if check.get_error():
        raise ValueError("合成器未提供这个游戏窗口的独立画面。可以改用游戏保存的截图。")
    try:
        geom = pixmap.get_geometry()
        left, top, right, bottom = box or (0, 0, geom.width, geom.height)
        left, top = max(0, left), max(0, top)
        width, height = min(right, geom.width) - left, min(bottom, geom.height) - top
        if box and (width <= 0 or height <= 0):
            # A cached position can be outside the window after a resolution change.
            return Image.new("RGB", (0, 0))
        if not width or not height or width * height > MAX_PIXELS:
            raise ValueError("无法读取这个尺寸的游戏窗口。")
        server = connection.display.info
        fmt = next((f for f in server.pixmap_formats if f.depth == geom.depth), None)
        if visual_id is None:
            visual_id = window.get_attributes().visual
        visual = next((v for d in connection.screen().allowed_depths for v in d.visuals
                       if v.visual_id == visual_id), None)
        if not fmt or fmt.bits_per_pixel not in (24, 32) or not visual or (
                visual.red_mask, visual.green_mask, visual.blue_mask) != (0xff0000, 0xff00, 0xff):
            raise ValueError("这个窗口使用了暂不支持的像素格式，请用游戏保存的截图。")
        little = server.image_byte_order == X.LSBFirst
        if fmt.bits_per_pixel == 32:
            mode = "BGRX" if little else "XRGB"
        else:
            mode = "BGR" if little else "RGB"
        stride = ((width * fmt.bits_per_pixel + fmt.scanline_pad - 1) // fmt.scanline_pad) * (fmt.scanline_pad // 8)
        def read_rows(source, x, y, rows):
            frame = source.get_image(x, y, width, rows, X.ZPixmap, 0xffffffff)
            return Image.frombytes("RGB", (width, rows), frame.data, "raw", mode, stride)

        rows_per_read = max(1, _IMAGE_REPLY_BYTES // stride)
        if height <= rows_per_read:
            return read_rows(pixmap, left, top, height)

        # One server-side copy freezes the selected game surface. All strips
        # then belong to the same frame even if WoW redraws during transfer.
        frozen = pixmap.create_pixmap(width, height, geom.depth)
        try:
            gc = frozen.create_gc(graphics_exposures=False)
            try:
                copy_error = error.CatchError()
                frozen.copy_area(gc, pixmap, left, top, width, height, 0, 0, onerror=copy_error)
                connection.sync()
            finally:
                gc.free(onerror=error.CatchError())
            if copy_error.get_error():
                return read_rows(pixmap, left, top, height)

            image = Image.new("RGB", (width, height))
            for y in range(0, height, rows_per_read):
                strip = read_rows(frozen, 0, y, min(rows_per_read, height - y))
                image.paste(strip, (0, y))
            return image
        finally:
            frozen.free(onerror=error.CatchError())
    finally:
        pixmap.free(onerror=error.CatchError())


class WindowCapture:
    """A single reader owns the X connection. Window surfaces are always acquired afresh."""

    def __init__(self, watch=True):
        self.watch = watch
        self.connection = self.window = self._visual_id = None

    def close(self):
        if self.connection is None:
            return
        from Xlib.error import ConnectionClosedError
        try:
            self.connection.close()
        except (ConnectionClosedError, OSError):
            pass
        finally:
            self.connection = self.window = self._visual_id = None

    def _selection_changed(self):
        from Xlib import X
        changed = False
        for _ in range(self.connection.pending_events()):
            event = self.connection.next_event()
            if event.type in (X.CreateNotify, X.DestroyNotify, X.MapNotify, X.UnmapNotify, X.ReparentNotify):
                changed = True
            elif event.type == X.PropertyNotify and (
                    event.atom == self.atoms["_NET_CLIENT_LIST"]
                    or (getattr(event, "window", None) in (None, self.window) and event.atom in self.watched_atoms)):
                changed = True
        return changed

    def read(self, box=None):
        try:
            from Xlib import X, Xatom, display, error
        except ImportError as exc:
            raise ValueError("实时窗口查询支持 Linux X11/XWayland。可用 source=saved 查询游戏截图。") from exc
        try:
            if self.connection is None:
                try:
                    self.connection = display.Display(os.environ.get("WOW_DISPLAY") or os.environ.get("DISPLAY"))
                except (error.DisplayError, OSError) as exc:
                    raise ValueError("无法连接游戏所在的 X11 显示器。请传入 WOW_DISPLAY 与会话的 XAUTHORITY，"
                                     "或用 source=saved 读取游戏截图。") from exc
                if not self.connection.has_extension("Composite"):
                    self.close()
                    raise ValueError("显示器未提供 XComposite，请用游戏保存的截图。")
                self.atoms = {name: self.connection.intern_atom(name) for name in
                              ("_NET_WM_NAME", "_NET_WM_PID", "_NET_CLIENT_LIST")}
                if self.watch:
                    self.watched_atoms = {*self.atoms.values(), Xatom.WM_NAME, Xatom.WM_CLASS}
                    if not os.environ.get("WOW_WINDOW_ID"):
                        self.connection.screen().root.change_attributes(event_mask=X.PropertyChangeMask | X.SubstructureNotifyMask)

            changed = self.watch and self._selection_changed()
            if changed or self.window is None or not _is_game_window(self.window, self.atoms):
                self.window = _find_window(self.connection, self.atoms, self.watch)
                self._visual_id = None
            if self._visual_id is None and hasattr(self.window, "get_attributes"):
                self._visual_id = self.window.get_attributes().visual
            if self._visual_id is None:
                image = _read_surface(self.connection, self.window, box)
            else:
                image = _read_surface(self.connection, self.window, box, visual_id=self._visual_id)
            return {"source": "live", "captured_at": utc_time(time.time()), "window_id": hex(self.window.id)}, image
        except (error.XError, error.ConnectionClosedError, OSError) as exc:
            self.close()
            raise ValueError("读取时游戏窗口发生了变化，请重新查询。") from exc
        except ValueError:
            self.window = self._visual_id = None
            raise


def live_frame(box=None):
    with closing(WindowCapture(watch=False)) as capture:
        return capture.read(box)
