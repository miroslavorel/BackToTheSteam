@tool
extends VBoxContainer
## Dock UI for the FBX Placer plugin.
##
## 1. Pick an FBX file from the project (Browse… or select it in the FileSystem dock and press "Use Selected").
## 2. Every material used by the model is listed with a texture field for each map.
##    Only textures inside the model's folder (and its subfolders) can be chosen.
## 3. "Place in Scene" instances the model into the open scene with the new materials,
##    keeping the transforms that were saved in the FBX (location, rotation, scale).

const MODEL_EXTENSIONS := ["fbx", "glb", "gltf", "blend", "obj", "dae"]

## Texture slots shown for every material: [label, BaseMaterial3D property].
const TEXTURE_SLOTS := [
	["Albedo / Base Color", "albedo_texture"],
	["Normal", "normal_texture"],
	["Roughness", "roughness_texture"],
	["Metallic", "metallic_texture"],
	["Ambient Occlusion", "ao_texture"],
	["Emission", "emission_texture"],
]

## Dropdown metadata meaning "keep the texture the model already has" (e.g. embedded in the FBX).
const ORIGINAL_TEXTURE := "<original>"
## Thumbnail sizes in pixels: in the open list, and on the dropdown button for the chosen texture.
const LIST_ICON_SIZE := 48
const BUTTON_ICON_SIZE := 24

var undo_redo: EditorUndoRedoManager

var _model_path := ""
var _packed: PackedScene
## One entry per unique material on the model:
## { name: String, source: Material, targets: Array[[NodePath, int]], pickers: { property: OptionButton } }
var _entries: Array = []
## Texture thumbnails made by the editor, by res:// path.
var _thumbnails := {}

var _path_edit: LineEdit
var _file_dialog: EditorFileDialog
var _materials_box: VBoxContainer
var _keep_world_check: CheckBox
var _save_check: CheckBox
var _place_button: Button
var _status: Label


func _ready() -> void:
	if _path_edit:
		return
	_build_ui()


# ---------------------------------------------------------------------------
# UI
# ---------------------------------------------------------------------------

func _build_ui() -> void:
	add_theme_constant_override("separation", 6)

	var model_label := Label.new()
	model_label.text = "Model"
	add_child(model_label)

	var path_row := HBoxContainer.new()
	add_child(path_row)

	_path_edit = LineEdit.new()
	_path_edit.editable = false
	_path_edit.placeholder_text = "No model selected"
	_path_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	path_row.add_child(_path_edit)

	var browse := Button.new()
	browse.text = "Browse…"
	browse.pressed.connect(_on_browse_pressed)
	path_row.add_child(browse)

	var use_selected := Button.new()
	use_selected.text = "Use Selected"
	use_selected.tooltip_text = "Use the model currently selected in the FileSystem dock."
	use_selected.pressed.connect(_on_use_selected_pressed)
	add_child(use_selected)

	add_child(HSeparator.new())

	var mat_label := Label.new()
	mat_label.text = "Materials"
	add_child(mat_label)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.custom_minimum_size.y = 200
	add_child(scroll)

	_materials_box = VBoxContainer.new()
	_materials_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_materials_box.add_theme_constant_override("separation", 10)
	scroll.add_child(_materials_box)

	add_child(HSeparator.new())

	_keep_world_check = CheckBox.new()
	_keep_world_check.text = "Keep exported world transform"
	_keep_world_check.tooltip_text = "On: the model lands exactly where it was in the 3D program, even if the parent node is moved/rotated/scaled.\nOff: the exported transform is applied relative to the parent node."
	_keep_world_check.button_pressed = true
	add_child(_keep_world_check)

	_save_check = CheckBox.new()
	_save_check.text = "Save materials as .tres files"
	_save_check.tooltip_text = "Saves the new materials into a '<model>_materials' folder next to the model so they can be reused. Otherwise they are stored inside the scene."
	add_child(_save_check)

	_place_button = Button.new()
	_place_button.text = "Place in Scene"
	_place_button.disabled = true
	_place_button.pressed.connect(_on_place_pressed)
	add_child(_place_button)

	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_status)

	_file_dialog = EditorFileDialog.new()
	_file_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	_file_dialog.access = EditorFileDialog.ACCESS_RESOURCES
	_file_dialog.title = "Select a 3D Model"
	_file_dialog.add_filter("*.fbx", "FBX Model")
	_file_dialog.add_filter("*.glb, *.gltf", "glTF Model")
	_file_dialog.file_selected.connect(_load_model)
	add_child(_file_dialog)


func _rebuild_material_list() -> void:
	for child in _materials_box.get_children():
		child.queue_free()

	if _entries.is_empty():
		var empty := Label.new()
		empty.text = "This model has no meshes."
		_materials_box.add_child(empty)
		return

	var model_dir := _model_path.get_base_dir()
	var prefix := model_dir if model_dir.ends_with("/") else model_dir + "/"
	var textures := _find_textures_in(model_dir)

	var source_label := Label.new()
	source_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	if textures.is_empty():
		source_label.text = "No textures found in %s (or its subfolders)." % model_dir
		source_label.add_theme_color_override("font_color", get_theme_color("warning_color", "Editor"))
	else:
		source_label.text = "Textures from %s (%d found)" % [model_dir, textures.size()]
	_materials_box.add_child(source_label)

	for entry in _entries:
		var panel := PanelContainer.new()
		_materials_box.add_child(panel)

		var vbox := VBoxContainer.new()
		panel.add_child(vbox)

		var title := Label.new()
		var surfaces: int = entry.targets.size()
		title.text = "%s  (%d surface%s)" % [entry.name, surfaces, "" if surfaces == 1 else "s"]
		title.add_theme_color_override("font_color", get_theme_color("accent_color", "Editor"))
		vbox.add_child(title)

		if entry.source != null and not (entry.source is BaseMaterial3D):
			var warn := Label.new()
			warn.text = "Not a standard material (%s). It will be replaced by a StandardMaterial3D if you assign textures." % entry.source.get_class()
			warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			warn.add_theme_color_override("font_color", get_theme_color("warning_color", "Editor"))
			vbox.add_child(warn)

		var grid := GridContainer.new()
		grid.columns = 2
		grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		vbox.add_child(grid)

		for slot in TEXTURE_SLOTS:
			var label := Label.new()
			label.text = slot[0]
			grid.add_child(label)

			# Pre-select what the FBX already has, so "(none)" really means "no texture".
			var original: Texture2D = entry.source.get(slot[1]) if entry.source is BaseMaterial3D else null
			var picker := _make_texture_option(textures, prefix, original)
			grid.add_child(picker)
			entry.pickers[slot[1]] = picker

	# Thumbnails are made in the background; the dropdowns get their icons when each is ready.
	var previewer := EditorInterface.get_resource_previewer()
	for path in textures:
		if not _thumbnails.has(path):
			previewer.queue_resource_preview(path, self, &"_on_thumbnail_ready", null)


func _on_thumbnail_ready(path: String, preview: Texture2D, _small_preview: Texture2D, _userdata: Variant) -> void:
	if preview == null:
		return
	_thumbnails[path] = preview
	for entry in _entries:
		for prop in entry.pickers:
			var option: OptionButton = entry.pickers[prop]
			if not is_instance_valid(option):
				continue
			for i in option.item_count:
				if option.get_item_metadata(i) == path:
					option.set_item_icon(i, preview)


## Thumbnail for the "(keep model's texture)" item; [param userdata] is [OptionButton, item index].
func _on_original_thumbnail_ready(_path: String, preview: Texture2D, _small_preview: Texture2D, userdata: Variant) -> void:
	var option: OptionButton = userdata[0]
	if preview and is_instance_valid(option):
		option.set_item_icon(userdata[1], preview)


## Dropdown with "(none)", optionally "(keep model's texture)", and every texture in the model folder.
func _make_texture_option(textures: PackedStringArray, prefix: String, original: Texture2D) -> OptionButton:
	var option := OptionButton.new()
	option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	option.custom_minimum_size.x = 140
	option.fit_to_longest_item = false
	option.clip_text = true
	# Big thumbnails in the open list, a smaller one on the button for the chosen texture.
	option.add_theme_constant_override("icon_max_width", BUTTON_ICON_SIZE)
	option.get_popup().add_theme_constant_override("icon_max_width", LIST_ICON_SIZE)

	option.add_item("(none)")
	option.set_item_metadata(0, "")
	var selected := 0

	var original_path := original.resource_path if original else ""
	if original and not textures.has(original_path):
		# Embedded in the model or stored elsewhere: can still be kept, just not picked.
		option.add_item("(keep model's texture)")
		selected = option.item_count - 1
		option.set_item_metadata(selected, ORIGINAL_TEXTURE)
		EditorInterface.get_resource_previewer().queue_edited_resource_preview(
				original, self, &"_on_original_thumbnail_ready", [option, selected])

	for path in textures:
		option.add_item(path.trim_prefix(prefix))
		var idx := option.item_count - 1
		option.set_item_metadata(idx, path)
		option.set_item_tooltip(idx, path)
		if _thumbnails.has(path):
			option.set_item_icon(idx, _thumbnails[path])
		if path == original_path:
			selected = idx

	option.select(selected)
	option.tooltip_text = "Only textures inside the model's folder are listed."
	return option


## All imported textures in [param dir] and its subfolders, as sorted res:// paths.
func _find_textures_in(dir: String) -> PackedStringArray:
	var result := PackedStringArray()
	var fs_dir := EditorInterface.get_resource_filesystem().get_filesystem_path(dir)
	if fs_dir:
		_collect_textures(fs_dir, result)
	result.sort()
	return result


func _collect_textures(dir: EditorFileSystemDirectory, out: PackedStringArray) -> void:
	for i in dir.get_file_count():
		if ClassDB.is_parent_class(dir.get_file_type(i), &"Texture2D"):
			out.append(dir.get_file_path(i))
	for i in dir.get_subdir_count():
		_collect_textures(dir.get_subdir(i), out)


## The texture currently chosen for [param prop] in [param entry]'s dropdown.
func _picked_texture(entry: Dictionary, prop: String) -> Texture2D:
	var option: OptionButton = entry.pickers[prop]
	var choice: String = option.get_item_metadata(option.selected)
	if choice == ORIGINAL_TEXTURE:
		return entry.source.get(prop)
	if choice == "":
		return null
	return load(choice) as Texture2D


func _set_status(text: String, is_error := false) -> void:
	_status.text = text
	if is_error:
		_status.add_theme_color_override("font_color", get_theme_color("error_color", "Editor"))
	else:
		_status.remove_theme_color_override("font_color")


# ---------------------------------------------------------------------------
# Model selection
# ---------------------------------------------------------------------------

func _on_browse_pressed() -> void:
	if _model_path != "":
		_file_dialog.current_dir = _model_path.get_base_dir()
	_file_dialog.popup_file_dialog()


func _on_use_selected_pressed() -> void:
	for path in EditorInterface.get_selected_paths():
		if path.get_extension().to_lower() in MODEL_EXTENSIONS:
			_load_model(path)
			return
	_set_status("Select a model file (.fbx) in the FileSystem dock first.", true)


func _load_model(path: String) -> void:
	_entries.clear()
	_packed = null
	_model_path = ""
	_path_edit.text = path
	_place_button.disabled = true

	# Check the import result first: loading a model whose import failed only adds more errors.
	var import_problem := _find_import_problem(path)
	if import_problem != "":
		_rebuild_material_list()
		_set_status(import_problem, true)
		return

	if not ResourceLoader.exists(path, "PackedScene"):
		_rebuild_material_list()
		_set_status("Could not load '%s' as a scene. Make sure Godot has imported it (check the Import dock)." % path, true)
		return

	_packed = ResourceLoader.load(path, "PackedScene") as PackedScene
	if _packed == null:
		_rebuild_material_list()
		_set_status("Could not load '%s'." % path, true)
		return

	_model_path = path
	var preview := _packed.instantiate()
	_entries = _collect_materials(preview)
	preview.free()

	_rebuild_material_list()
	_place_button.disabled = false
	_set_status("Loaded %s — %d material(s)." % [path.get_file(), _entries.size()])


## Returns a message if Godot failed to import [param path] (its imported scene file is missing),
## or "" when the import looks fine.
func _find_import_problem(path: String) -> String:
	var import_cfg := ConfigFile.new()
	if import_cfg.load(path + ".import") != OK:
		return ""  # not imported yet / no import file: let the normal loading report it
	var imported: String = import_cfg.get_value("remap", "path", "")
	if imported == "" or FileAccess.file_exists(imported):
		return ""

	var message := "Godot could not import '%s' (see the Output panel for the importer's errors)." % path.get_file()
	if path.get_extension().to_lower() == "fbx":
		var unsupported := _fbx_unsupported_light_types(path)
		if not unsupported.is_empty():
			message += ("\n\nThis FBX contains %s light(s). Godot's FBX importer can't handle those, and one such light makes the whole import fail."
					+ "\nFix it in Blender: either change those lights to Point/Spot, or untick 'Light' under Object Types in the FBX export settings and add the lights in Godot instead. Then re-export.") \
					% " and ".join(unsupported)
	return message


## FBX light types Godot can't import that appear in [param path], e.g. ["Area"].
## Reads the LightType values straight from a binary FBX file.
func _fbx_unsupported_light_types(path: String) -> PackedStringArray:
	var result := PackedStringArray()
	var data := FileAccess.get_file_as_bytes(path)
	if data.size() < 27 or data.slice(0, 18).get_string_from_ascii() != "Kaydara FBX Binary":
		return result  # ASCII FBX or unreadable: can't tell
	var key := "LightType".to_ascii_buffer()
	var names := {3: "Area", 4: "Volume"}
	var pos := _find_bytes(data, key, 0)
	while pos != -1:
		# Property layout after the name: S "enum", S "", S "", I <value>
		var i := pos + key.size()
		var ok := true
		for _s in 3:
			if i + 5 > data.size() or data[i] != 0x53:  # 'S'
				ok = false
				break
			i += 5 + data.decode_u32(i + 1)
		if ok and i + 5 <= data.size() and data[i] == 0x49:  # 'I'
			var light_type := data.decode_s32(i + 1)
			if names.has(light_type) and not result.has(names[light_type]):
				result.append(names[light_type])
		pos = _find_bytes(data, key, pos + key.size())
	return result


func _find_bytes(data: PackedByteArray, needle: PackedByteArray, from: int) -> int:
	var first := needle[0]
	var i := data.find(first, from)
	while i != -1 and i + needle.size() <= data.size():
		if data.slice(i, i + needle.size()) == needle:
			return i
		i = data.find(first, i + 1)
	return -1


## Finds every unique material on every mesh surface of the model.
func _collect_materials(root: Node) -> Array:
	var by_key := {}
	var result: Array = []

	var meshes: Array[Node] = root.find_children("*", "MeshInstance3D", true, false)
	if root is MeshInstance3D:
		meshes.push_front(root)

	for mi: MeshInstance3D in meshes:
		if mi.mesh == null:
			continue
		var node_path := root.get_path_to(mi)
		for surface in mi.mesh.get_surface_count():
			var mat := mi.get_surface_override_material(surface)
			if mat == null:
				mat = mi.mesh.surface_get_material(surface)

			var key: Variant = mat.get_instance_id() if mat else &"__no_material__"
			if not by_key.has(key):
				var mat_name := "(no material)"
				if mat:
					mat_name = mat.resource_name if mat.resource_name != "" else "Material %d" % (result.size() + 1)
				var entry := {
					"name": mat_name,
					"source": mat,
					"targets": [],
					"pickers": {},
				}
				by_key[key] = entry
				result.append(entry)
			by_key[key].targets.append([node_path, surface])

	return result


# ---------------------------------------------------------------------------
# Placing
# ---------------------------------------------------------------------------

func _on_place_pressed() -> void:
	if _packed == null:
		_set_status("Select a model first.", true)
		return

	var scene_root := EditorInterface.get_edited_scene_root()
	if scene_root == null:
		_set_status("Open (or create) a 3D scene first.", true)
		return

	var parent := _get_target_parent(scene_root)

	# GEN_EDIT_STATE_INSTANCE keeps it linked to the FBX file (like dragging it into the scene),
	# so re-importing the FBX updates the placed model.
	var instance := _packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE) as Node3D
	if instance == null:
		_set_status("The model's root is not a 3D node, can't place it.", true)
		return
	instance.scene_file_path = _model_path
	instance.name = _model_path.get_file().get_basename().validate_node_name()

	# The instance root has the transform the FBX was exported with (normally identity; the objects
	# inside keep their own location/rotation/scale from the 3D program). If the parent is
	# transformed, compensate so the model still ends up at its exported world position.
	if _keep_world_check.button_pressed and parent is Node3D:
		instance.transform = (parent as Node3D).global_transform.affine_inverse() * instance.transform

	var changed := _apply_materials(instance)

	undo_redo.create_action("Place model %s" % _model_path.get_file())
	undo_redo.add_do_method(parent, "add_child", instance, true)
	undo_redo.add_do_method(instance, "set_owner", scene_root)
	if changed > 0:
		# Godot only saves changes made to nodes inside an instanced scene (our material overrides)
		# when "Editable Children" is on for that instance.
		undo_redo.add_do_method(scene_root, "set_editable_instance", instance, true)
		undo_redo.add_undo_method(scene_root, "set_editable_instance", instance, false)
	undo_redo.add_do_reference(instance)
	undo_redo.add_undo_method(parent, "remove_child", instance)
	undo_redo.commit_action()

	var selection := EditorInterface.get_selection()
	selection.clear()
	selection.add_node(instance)

	_set_status("Placed '%s' under '%s' (%d material(s) changed)." % [instance.name, parent.name, changed])


## Uses the node selected in the Scene dock as parent, otherwise the scene root.
func _get_target_parent(scene_root: Node) -> Node:
	for node in EditorInterface.get_selection().get_selected_nodes():
		if node == scene_root or scene_root.is_ancestor_of(node):
			# Don't put the model inside another instanced scene (e.g. a previously placed model).
			while node != scene_root and node.owner != scene_root:
				node = node.get_parent()
			return node
	return scene_root


## Builds the new materials and assigns them as surface overrides. Returns how many changed.
func _apply_materials(instance: Node) -> int:
	var changed := 0
	var save_dir := ""
	if _save_check.button_pressed:
		save_dir = _model_path.get_base_dir().path_join(_model_path.get_file().get_basename() + "_materials")
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(save_dir))

	for entry in _entries:
		if not _has_texture_changes(entry):
			continue
		var mat := _build_material(entry)

		if save_dir != "":
			var file := save_dir.path_join(entry.name.validate_filename() + ".tres")
			mat.take_over_path(file)
			var err := ResourceSaver.save(mat, file)
			if err != OK:
				push_error("FBX Placer: could not save material to %s (error %d)" % [file, err])

		for target in entry.targets:
			var mi := instance.get_node_or_null(target[0]) as MeshInstance3D
			if mi:
				mi.set_surface_override_material(target[1], mat)
		changed += 1

	if save_dir != "" and changed > 0:
		EditorInterface.get_resource_filesystem().scan()
	return changed


func _has_texture_changes(entry: Dictionary) -> bool:
	for prop in entry.pickers:
		var tex: Resource = _picked_texture(entry, prop)
		var original: Resource = entry.source.get(prop) if entry.source is BaseMaterial3D else null
		if tex != original:
			return true
	return false


func _build_material(entry: Dictionary) -> BaseMaterial3D:
	var mat: BaseMaterial3D
	if entry.source is BaseMaterial3D:
		mat = entry.source.duplicate()
	else:
		mat = StandardMaterial3D.new()
	mat.resource_name = entry.name

	for prop in entry.pickers:
		mat.set(prop, _picked_texture(entry, prop))

	# Turn on the features the textures need, otherwise Godot ignores them.
	if mat.normal_texture:
		mat.normal_enabled = true
	if mat.ao_texture:
		mat.ao_enabled = true
	if mat.metallic_texture and is_zero_approx(mat.metallic):
		mat.metallic = 1.0  # metallic value multiplies the texture
	if mat.roughness_texture and is_zero_approx(mat.roughness):
		mat.roughness = 1.0  # roughness value multiplies the texture
	if mat.emission_texture:
		mat.emission_enabled = true
		if mat.emission == Color.BLACK:
			mat.emission = Color.WHITE
	return mat
