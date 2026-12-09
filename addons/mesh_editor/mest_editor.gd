@tool
extends EditorPlugin

const MeshInspectorPlugin := preload("mesh_inspector_plugin.gd")

var _inspector_plugin: EditorInspectorPlugin

## Material pick mode: while set, the next left click in the 3D view picks the material under
## the cursor and calls this with (picked: Material, mesh: MeshInstance3D) instead of selecting.
var _pick_callback := Callable()
var _pick_owner: Object
## Ray-test data per mesh, built on demand while picking: { mesh id: [TriangleMesh, face starts] }
var _hit_cache := {}


func _enter_tree() -> void:
	_inspector_plugin = MeshInspectorPlugin.new()
	_inspector_plugin.undo_redo = get_undo_redo()
	_inspector_plugin.editor_plugin = self
	add_inspector_plugin(_inspector_plugin)
	# Needed to see clicks in the 3D view no matter which node is selected.
	set_input_event_forwarding_always_enabled()


func _exit_tree() -> void:
	cancel_pick()
	if _inspector_plugin:
		remove_inspector_plugin(_inspector_plugin)
		_inspector_plugin = null


# ---------------------------------------------------------------------------
# Material pick mode
# ---------------------------------------------------------------------------

func start_pick(owner: Object, callback: Callable) -> void:
	cancel_pick()
	_pick_owner = owner
	_pick_callback = callback
	_hit_cache.clear()


## Stops picking. With [param owner], only if that object started it.
func cancel_pick(owner: Object = null) -> void:
	if owner != null and owner != _pick_owner:
		return
	var callback := _pick_callback
	_pick_callback = Callable()
	_pick_owner = null
	_hit_cache.clear()
	if callback.is_valid():
		callback.call(null, null)  # tells the panel picking ended without a result


func is_picking(owner: Object) -> bool:
	return _pick_callback.is_valid() and _pick_owner == owner


func _forward_3d_gui_input(camera: Camera3D, event: InputEvent) -> int:
	if not _pick_callback.is_valid():
		return AFTER_GUI_INPUT_PASS

	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		cancel_pick()
		return AFTER_GUI_INPUT_STOP

	var click := event as InputEventMouseButton
	if click == null or not click.pressed or click.button_index != MOUSE_BUTTON_LEFT:
		return AFTER_GUI_INPUT_PASS  # camera movement etc. keeps working

	var hit := _material_under_cursor(camera, click.position)
	if hit.is_empty():
		return AFTER_GUI_INPUT_STOP  # clicked empty space: keep waiting for a model
	var callback := _pick_callback
	_pick_callback = Callable()
	_pick_owner = null
	_hit_cache.clear()
	callback.call(hit.material, hit.mesh)
	return AFTER_GUI_INPUT_STOP


## Returns { mesh: MeshInstance3D, material: Material } for the closest surface under the
## cursor, or {} if nothing with a material is there.
func _material_under_cursor(camera: Camera3D, screen_pos: Vector2) -> Dictionary:
	var scene_root := EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return {}
	var origin := camera.project_ray_origin(screen_pos)
	var dir := camera.project_ray_normal(screen_pos)

	var meshes: Array[Node] = scene_root.find_children("*", "MeshInstance3D", true, false)
	if scene_root is MeshInstance3D:
		meshes.append(scene_root)

	var best := {}
	var best_dist := INF
	for node in meshes:
		var mi := node as MeshInstance3D
		if mi.mesh == null or not mi.is_visible_in_tree():
			continue
		# Cheap bounding box test first, in the mesh's own space.
		var to_local := mi.global_transform.affine_inverse()
		var local_origin := to_local * origin
		var local_dir := (to_local.basis * dir).normalized()
		if mi.get_aabb().intersects_ray(local_origin, local_dir) == null:
			continue

		var data: Array = _hit_data(mi.mesh)
		var tri: TriangleMesh = data[0]
		if tri == null:
			continue
		var result := tri.intersect_ray(local_origin, local_dir)
		if result.is_empty():
			continue
		var dist := origin.distance_to(mi.global_transform * (result.position as Vector3))
		if dist >= best_dist:
			continue
		var surface := _surface_of_face(data[1], result.face_index)
		var mat := mi.get_active_material(surface) if surface >= 0 else null
		if mat == null:
			continue
		best_dist = dist
		best = {"mesh": mi, "material": mat}
	return best


func _hit_data(mesh: Mesh) -> Array:
	var key := mesh.get_instance_id()
	if not _hit_cache.has(key):
		# Faces are listed surface after surface (triangle surfaces only), so remember where
		# each surface's faces start to turn a hit face back into a surface index.
		var starts := PackedInt32Array()
		var count := 0
		for s in mesh.get_surface_count():
			starts.append(count)
			count += _surface_face_count(mesh, s)
		_hit_cache[key] = [mesh.generate_triangle_mesh(), starts]
	return _hit_cache[key]


func _surface_face_count(mesh: Mesh, surface: int) -> int:
	if mesh is ArrayMesh:
		var am := mesh as ArrayMesh
		if am.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
			return 0
		var indices := am.surface_get_array_index_len(surface)
		return (indices if indices > 0 else am.surface_get_array_len(surface)) / 3
	var arrays := mesh.surface_get_arrays(surface)
	var index_array: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
	if not index_array.is_empty():
		return index_array.size() / 3
	return (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3


func _surface_of_face(starts: PackedInt32Array, face: int) -> int:
	for s in range(starts.size() - 1, -1, -1):
		if face >= starts[s]:
			return s
	return -1
