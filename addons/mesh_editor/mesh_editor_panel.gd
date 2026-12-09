@tool
extends VBoxContainer
## Unity-style "Mesh Renderer + Materials" section shown at the top of the Inspector.
##
## - Mesh Renderer: double sided (all materials) and cast shadows for every mesh in the model.
## - One foldable section per material with its main settings (color, metallic, roughness, ...).
##
## Materials that come from the imported model file (FBX, glTF, ...) can't be saved when edited
## directly, so on the first change a copy is made and assigned as a surface override in this scene
## (Unity's "make the material editable"). Standalone .tres materials are edited in place, so the
## change shows everywhere that material is used, like a material asset in Unity.

const TRANSPARENCY_MODES := ["Opaque", "Alpha", "Alpha Scissor", "Alpha Hash", "Depth Pre-Pass"]
const SHADOW_MODES := ["Off", "On", "Double Sided", "Shadows Only"]
const MATERIAL_FILE_EXTENSIONS := ["tres", "res", "material"]
## Assigning one of these textures also turns on the feature, otherwise Godot ignores the texture.
const TEXTURE_FEATURES := {
	"normal_texture": "normal_enabled",
	"ao_texture": "ao_enabled",
	"emission_texture": "emission_enabled",
}

## Material sections that are unfolded, by material name. Kept while the editor runs.
static var _expanded := {}

var _node: Node3D
var _undo_redo: EditorUndoRedoManager
var _meshes: Array[MeshInstance3D] = []
## One per unique material in the model:
## { name: String, material: Material, targets: Array of [MeshInstance3D, surface], needs_copy: bool }
## surface == -1 means the mesh's material_override (which replaces all its surfaces).
var _entries: Array = []
var _rebuild_queued := false
## The Mesh Editor EditorPlugin, which does the clicking/ray test in the 3D view.
var _plugin: EditorPlugin
## The material "Pick" button that is currently waiting for a click in the 3D view.
var _pick_button: Button
## Last message shown under the header (survives rebuilds).
var _message := ""
var _message_is_error := false
var _message_label: Label


func setup(node: Node3D, undo_redo: EditorUndoRedoManager, plugin: EditorPlugin) -> void:
	_node = node
	_undo_redo = undo_redo
	_plugin = plugin
	# Refresh after Undo/Redo so the fields show the restored values.
	_undo_redo.version_changed.connect(_queue_rebuild)


func _ready() -> void:
	add_theme_constant_override("separation", 6)
	_rebuild()


# ---------------------------------------------------------------------------
# Reading the model
# ---------------------------------------------------------------------------

func _collect() -> void:
	_meshes.clear()
	_entries.clear()
	if _node is MeshInstance3D:
		_meshes.append(_node)
	for child in _node.find_children("*", "MeshInstance3D", true, false):
		_meshes.append(child)

	var scene_root := EditorInterface.get_edited_scene_root()
	var by_key := {}
	for mi in _meshes:
		if mi.mesh == null:
			continue
		for surface in mi.mesh.get_surface_count():
			var target_surface := -1 if mi.material_override else surface
			if target_surface == -1 and surface > 0:
				continue  # material_override covers every surface, list the mesh once
			var mat := mi.get_active_material(surface)
			var key: Variant = mat.get_instance_id() if mat else &"__none__"
			if not by_key.has(key):
				var entry := {
					"name": _material_name(mat, by_key.size()),
					# Surfaces with no material get a fresh StandardMaterial3D on the first change.
					"material": mat if mat else StandardMaterial3D.new(),
					"targets": [],
					"needs_copy": false,
				}
				by_key[key] = entry
				_entries.append(entry)
			var e: Dictionary = by_key[key]
			e.targets.append([mi, target_surface])
			if mat == null or not _can_edit_in_place(mi, target_surface, mat, scene_root):
				e.needs_copy = true


func _material_name(mat: Material, index: int) -> String:
	if mat == null:
		return "(no material)"
	if mat.resource_name != "":
		return mat.resource_name
	if _is_material_file(mat.resource_path):
		return mat.resource_path.get_file().get_basename()
	return "Material %d" % (index + 1)


## True when changing [param mat] directly is saved with this scene (or its own .tres file),
## false when it belongs to the imported model and needs a copy first.
func _can_edit_in_place(mi: MeshInstance3D, surface: int, mat: Material, scene_root: Node) -> bool:
	var path := mat.resource_path
	if _is_material_file(path):
		return true
	var is_override := mi.material_override == mat if surface == -1 else mi.get_surface_override_material(surface) == mat
	if not is_override:
		return false  # comes from the mesh itself, i.e. the imported model
	# Overrides created in this scene: not saved yet (no path) or saved inside this scene file.
	return path == "" or path.begins_with(scene_root.scene_file_path + "::")


func _is_material_file(path: String) -> bool:
	return path != "" and not path.contains("::") and path.get_extension().to_lower() in MATERIAL_FILE_EXTENSIONS


func _base_entries() -> Array:
	return _entries.filter(func(e: Dictionary) -> bool: return e.material is BaseMaterial3D)


# ---------------------------------------------------------------------------
# UI
# ---------------------------------------------------------------------------

func _queue_rebuild() -> void:
	if _rebuild_queued:
		return
	_rebuild_queued = true
	_rebuild.call_deferred()


func _exit_tree() -> void:
	_stop_picking()


func _stop_picking() -> void:
	if _pick_button and _plugin and _plugin.is_picking(_pick_button):
		_plugin.cancel_pick(_pick_button)
	_pick_button = null


func _rebuild() -> void:
	_rebuild_queued = false
	_stop_picking()
	for child in get_children():
		remove_child(child)
		child.queue_free()
	if not is_instance_valid(_node) or not _node.is_inside_tree():
		return

	_collect()
	_build_header()
	_build_renderer_section()
	for entry in _entries:
		_build_material_section(entry)
	add_child(HSeparator.new())


func _build_header() -> void:
	var row := HBoxContainer.new()
	add_child(row)

	var title := Label.new()
	title.text = "Mesh Editor"
	title.theme_type_variation = &"HeaderSmall"
	row.add_child(title)

	var info := Label.new()
	info.text = "%d mesh%s · %d material%s" % [
		_meshes.size(), "" if _meshes.size() == 1 else "es",
		_entries.size(), "" if _entries.size() == 1 else "s"]
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.modulate.a = 0.7
	row.add_child(info)

	var refresh := Button.new()
	refresh.icon = get_theme_icon(&"Reload", &"EditorIcons")
	refresh.flat = true
	refresh.tooltip_text = "Re-read the model (e.g. after changing materials elsewhere)."
	refresh.pressed.connect(_rebuild)
	row.add_child(refresh)

	_message_label = Label.new()
	_message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message_label.custom_minimum_size.x = 100
	add_child(_message_label)
	_show_message(_message, _message_is_error)


## Updates the message under the header in place (no rebuild, so a running pick isn't cancelled).
func _show_message(text: String, is_error := false) -> void:
	_message = text
	_message_is_error = is_error
	if not is_instance_valid(_message_label):
		return
	_message_label.text = text
	_message_label.visible = text != ""
	if is_error:
		_message_label.add_theme_color_override("font_color", get_theme_color(&"warning_color", &"Editor"))
	else:
		_message_label.add_theme_color_override("font_color", get_theme_color(&"accent_color", &"Editor"))


func _build_renderer_section() -> void:
	var fold := FoldableContainer.new()
	fold.title = "Mesh Renderer"
	add_child(fold)
	var grid := _grid(fold)

	# Double sided for the whole model = no back-face culling on every material.
	var base := _base_entries()
	var all_double := not base.is_empty() and base.all(
			func(e: Dictionary) -> bool: return e.material.cull_mode == BaseMaterial3D.CULL_DISABLED)
	var double := CheckBox.new()
	double.text = "On"
	double.button_pressed = all_double
	double.disabled = base.is_empty()
	double.tooltip_text = "Render both sides of every face, for all materials of this model."
	double.toggled.connect(func(on: bool) -> void:
		var cull := BaseMaterial3D.CULL_DISABLED if on else BaseMaterial3D.CULL_BACK
		_set_material_props(_base_entries(), {"cull_mode": cull}, "Set double sided"))
	_row(grid, "Double Sided", double)

	var shadows := OptionButton.new()
	shadows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for mode in SHADOW_MODES:
		shadows.add_item(mode)
	var modes := {}
	for mi in _meshes:
		modes[mi.cast_shadow] = true
	if modes.size() == 1:
		shadows.select(modes.keys()[0])
	else:
		shadows.add_item("(mixed)")
		shadows.set_item_disabled(shadows.item_count - 1, true)
		shadows.select(shadows.item_count - 1)
	shadows.item_selected.connect(func(index: int) -> void:
		_set_mesh_props({"cast_shadow": index}, "Set cast shadows"))
	_row(grid, "Cast Shadows", shadows)


func _build_material_section(entry: Dictionary) -> void:
	var fold := FoldableContainer.new()
	fold.title = entry.name
	fold.tooltip_text = "%s, used by %d surface(s)" % [entry.material.get_class(), entry.targets.size()]
	fold.folded = not _expanded.get(entry.name, false)
	add_child(fold)
	fold.add_title_bar_control(_make_pick_button(entry))

	var body := VBoxContainer.new()
	fold.add_child(body)
	# Build the fields only when the section is opened, big scenes can have many materials.
	if not fold.folded:
		_build_material_body(body, entry)
	fold.folding_changed.connect(func(is_folded: bool) -> void:
		_expanded[entry.name] = not is_folded
		if not is_folded and body.get_child_count() == 0:
			_build_material_body(body, entry))


## "Pick" button: click it, then click any model in the 3D view to use that model's material here.
func _make_pick_button(entry: Dictionary) -> Button:
	var button := Button.new()
	button.text = "Pick"
	button.icon = get_theme_icon(&"ColorPick", &"EditorIcons")
	button.toggle_mode = true
	button.flat = true
	button.tooltip_text = "Switch material: click this, then click a model in the 3D view.\nThis material slot will use the same material as the surface you clicked.\nEsc or click again to cancel."
	button.disabled = _plugin == null
	button.toggled.connect(func(on: bool) -> void:
		_stop_picking()  # also turns off another active Pick button
		if not on:
			return
		_pick_button = button
		_show_message("Click a model in the 3D view to use its material for '%s' (Esc to cancel)." % entry.name)
		_plugin.start_pick(button, func(mat: Material, mesh: MeshInstance3D) -> void:
			_on_material_picked(entry, button, mat, mesh)))
	return button


## Called by the plugin when the click happened (or with nulls when picking was cancelled).
func _on_material_picked(entry: Dictionary, button: Button, mat: Material, mesh: MeshInstance3D) -> void:
	if is_instance_valid(button):
		button.set_pressed_no_signal(false)
	if _pick_button == button:
		_pick_button = null
	if mat == null:
		_show_message("")
		return
	if mat == entry.material:
		_show_message("'%s' already uses that material." % entry.name)
		return
	_assign_material(entry, mat)
	_show_message("'%s' now uses material '%s' from %s." % [entry.name, _material_name(mat, 0), mesh.name])


func _build_material_body(body: VBoxContainer, entry: Dictionary) -> void:
	var mat: Material = entry.material
	if entry.needs_copy:
		_note(body, "From the imported model. Your first change makes a copy of it for this scene.")
	elif _is_material_file(mat.resource_path):
		_note(body, "Material file %s: changes apply everywhere it is used." % mat.resource_path)

	if mat is BaseMaterial3D:
		var grid := _section(body, "Surface")
		_add_check(grid, entry, "Double Sided", "cull_mode", BaseMaterial3D.CULL_DISABLED, BaseMaterial3D.CULL_BACK)
		_add_enum(grid, entry, "Transparency", "transparency", TRANSPARENCY_MODES)

		grid = _section(body, "Albedo")
		_add_color(grid, entry, "Color", "albedo_color", true)
		_add_texture(grid, entry, "Texture", "albedo_texture")

		grid = _section(body, "Metallic")
		_add_float(grid, entry, "Metallic", "metallic", 0.0, 1.0)
		_add_float(grid, entry, "Specular", "metallic_specular", 0.0, 1.0)
		_add_texture(grid, entry, "Texture", "metallic_texture")

		grid = _section(body, "Roughness")
		_add_float(grid, entry, "Roughness", "roughness", 0.0, 1.0)
		_add_texture(grid, entry, "Texture", "roughness_texture")

		grid = _section(body, "Normal Map")
		_add_check(grid, entry, "Enabled", "normal_enabled")
		_add_float(grid, entry, "Strength", "normal_scale", -16.0, 16.0)
		_add_texture(grid, entry, "Texture", "normal_texture")

		grid = _section(body, "Ambient Occlusion")
		_add_check(grid, entry, "Enabled", "ao_enabled")
		_add_float(grid, entry, "Strength", "ao_light_affect", 0.0, 1.0)
		_add_texture(grid, entry, "Texture", "ao_texture")

		grid = _section(body, "Emission")
		_add_check(grid, entry, "Enabled", "emission_enabled")
		_add_color(grid, entry, "Color", "emission", false)
		_add_float(grid, entry, "Intensity", "emission_energy_multiplier", 0.0, 16.0, true)
		_add_texture(grid, entry, "Texture", "emission_texture")

		grid = _section(body, "UV")
		_add_vec2(grid, entry, "Tiling", "uv1_scale")
		_add_vec2(grid, entry, "Offset", "uv1_offset")
	else:
		_note(body, "%s: open it in the Inspector to edit its parameters." % mat.get_class())

	var open := Button.new()
	open.text = "All Properties in Inspector"
	open.tooltip_text = "Opens this material in the Inspector to edit every setting."
	open.pressed.connect(func() -> void:
		_ensure_copies([entry])
		EditorInterface.edit_resource(entry.material))
	body.add_child(open)


# --- small builders --------------------------------------------------------

func _grid(parent: Control) -> GridContainer:
	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(grid)
	return grid


func _section(body: VBoxContainer, title: String) -> GridContainer:
	var label := Label.new()
	label.text = title
	label.theme_type_variation = &"HeaderSmall"
	body.add_child(label)
	return _grid(body)


func _row(grid: GridContainer, label_text: String, control: Control) -> void:
	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size.x = 90
	grid.add_child(label)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(control)


func _note(body: VBoxContainer, text: String) -> void:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = 100
	label.add_theme_color_override("font_color", get_theme_color(&"warning_color", &"Editor"))
	body.add_child(label)


func _action_name(entry: Dictionary, label_text: String) -> String:
	return "Mesh Editor: %s %s" % [entry.name, label_text]


func _add_float(grid: GridContainer, entry: Dictionary, label_text: String, prop: String,
		min_value: float, max_value: float, allow_greater := false) -> void:
	var slider := EditorSpinSlider.new()
	slider.min_value = min_value
	slider.max_value = max_value
	slider.step = 0.01
	slider.allow_greater = allow_greater
	slider.value = entry.material.get(prop)
	slider.value_changed.connect(func(value: float) -> void:
		_set_material_props([entry], {prop: value}, _action_name(entry, label_text), true))
	_row(grid, label_text, slider)


func _add_check(grid: GridContainer, entry: Dictionary, label_text: String, prop: String,
		on_value: Variant = true, off_value: Variant = false) -> void:
	var check := CheckBox.new()
	check.text = "On"
	check.button_pressed = entry.material.get(prop) == on_value
	check.toggled.connect(func(on: bool) -> void:
		_set_material_props([entry], {prop: on_value if on else off_value}, _action_name(entry, label_text)))
	_row(grid, label_text, check)


func _add_enum(grid: GridContainer, entry: Dictionary, label_text: String, prop: String, items: Array) -> void:
	var option := OptionButton.new()
	for item in items:
		option.add_item(item)
	option.select(entry.material.get(prop))
	option.item_selected.connect(func(index: int) -> void:
		_set_material_props([entry], {prop: index}, _action_name(entry, label_text)))
	_row(grid, label_text, option)


func _add_color(grid: GridContainer, entry: Dictionary, label_text: String, prop: String, alpha: bool) -> void:
	var picker := ColorPickerButton.new()
	picker.edit_alpha = alpha
	picker.custom_minimum_size.y = 24
	picker.color = entry.material.get(prop)
	picker.color_changed.connect(func(color: Color) -> void:
		_set_material_props([entry], {prop: color}, _action_name(entry, label_text), true))
	_row(grid, label_text, picker)


func _add_texture(grid: GridContainer, entry: Dictionary, label_text: String, prop: String) -> void:
	var picker := EditorResourcePicker.new()
	picker.base_type = "Texture2D"
	picker.edited_resource = entry.material.get(prop)
	picker.resource_changed.connect(func(texture: Resource) -> void:
		var props := {prop: texture}
		if texture and TEXTURE_FEATURES.has(prop):
			props[TEXTURE_FEATURES[prop]] = true
		_set_material_props([entry], props, _action_name(entry, prop.capitalize())))
	_row(grid, label_text, picker)


## Edits the X and Y of a Vector3 property (UV tiling / offset).
func _add_vec2(grid: GridContainer, entry: Dictionary, label_text: String, prop: String) -> void:
	var row := HBoxContainer.new()
	var current: Vector3 = entry.material.get(prop)
	for axis in 2:
		var slider := EditorSpinSlider.new()
		slider.label = "xy"[axis]
		slider.hide_slider = true
		slider.step = 0.01
		slider.allow_greater = true
		slider.allow_lesser = true
		slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		slider.value = current[axis]
		slider.value_changed.connect(func(value: float) -> void:
			var vec: Vector3 = entry.material.get(prop)
			vec[axis] = value
			_set_material_props([entry], {prop: vec}, _action_name(entry, label_text), true))
		row.add_child(slider)
	_row(grid, label_text, row)


# ---------------------------------------------------------------------------
# Changing things (all through Undo/Redo)
# ---------------------------------------------------------------------------

## Sets properties on the materials of [param entries]. [param merge] combines a slider drag
## or color pick into a single undo step.
func _set_material_props(entries: Array, props: Dictionary, action: String, merge := false) -> void:
	if entries.is_empty():
		return
	_ensure_copies(entries)
	_undo_redo.create_action(action, UndoRedo.MERGE_ENDS if merge else UndoRedo.MERGE_DISABLE,
			EditorInterface.get_edited_scene_root())
	for entry in entries:
		var mat: Material = entry.material
		for prop in props:
			_undo_redo.add_do_property(mat, prop, props[prop])
			_undo_redo.add_undo_property(mat, prop, mat.get(prop))
	_undo_redo.commit_action()
	if not merge:
		_queue_rebuild()  # e.g. "Double Sided" appears both per material and for the whole model


func _set_mesh_props(props: Dictionary, action: String) -> void:
	var scene_root := EditorInterface.get_edited_scene_root()
	_undo_redo.create_action(action, UndoRedo.MERGE_DISABLE, scene_root)
	for mi in _meshes:
		for prop in props:
			_undo_redo.add_do_property(mi, prop, props[prop])
			_undo_redo.add_undo_property(mi, prop, mi.get(prop))
	_add_editable_children_ops(_meshes, scene_root)
	_undo_redo.commit_action()
	_queue_rebuild()


## Makes every surface of [param entry] use [param mat] (the same material, shared, not a copy).
func _assign_material(entry: Dictionary, mat: Material) -> void:
	var scene_root := EditorInterface.get_edited_scene_root()
	_undo_redo.create_action("Mesh Editor: switch material %s" % entry.name, UndoRedo.MERGE_DISABLE, scene_root)
	var nodes: Array[MeshInstance3D] = []
	for target in entry.targets:
		var mi: MeshInstance3D = target[0]
		var surface: int = target[1]
		if surface == -1:
			_undo_redo.add_do_property(mi, "material_override", mat)
			_undo_redo.add_undo_property(mi, "material_override", mi.material_override)
		else:
			_undo_redo.add_do_method(mi, "set_surface_override_material", surface, mat)
			_undo_redo.add_undo_method(mi, "set_surface_override_material", surface,
					mi.get_surface_override_material(surface))
		nodes.append(mi)
	_add_editable_children_ops(nodes, scene_root)
	_undo_redo.commit_action()


## Gives every entry that still uses the imported model's material its own copy, assigned as
## a surface override, so changes are saved with this scene. Its own undo step.
func _ensure_copies(entries: Array) -> void:
	var to_copy := entries.filter(func(e: Dictionary) -> bool: return e.needs_copy)
	if to_copy.is_empty():
		return
	var scene_root := EditorInterface.get_edited_scene_root()
	_undo_redo.create_action("Mesh Editor: make materials editable", UndoRedo.MERGE_DISABLE, scene_root)
	var nodes: Array[MeshInstance3D] = []
	for entry in to_copy:
		var copy: Material = entry.material.duplicate()
		if entry.material.resource_name != "":
			copy.resource_name = entry.material.resource_name
		for target in entry.targets:
			var mi: MeshInstance3D = target[0]
			var surface: int = target[1]
			if surface == -1:
				_undo_redo.add_do_property(mi, "material_override", copy)
				_undo_redo.add_undo_property(mi, "material_override", mi.material_override)
			else:
				_undo_redo.add_do_method(mi, "set_surface_override_material", surface, copy)
				_undo_redo.add_undo_method(mi, "set_surface_override_material", surface,
						mi.get_surface_override_material(surface))
			nodes.append(mi)
		entry.material = copy
		entry.needs_copy = false
	_add_editable_children_ops(nodes, scene_root)
	_undo_redo.commit_action()


## Godot only saves changes to nodes inside an instanced model when "Editable Children" is on
## for that instance, so turn it on (inside the currently open action).
func _add_editable_children_ops(nodes: Array[MeshInstance3D], scene_root: Node) -> void:
	var done := {}
	for node in nodes:
		var instance: Node = node.owner
		while instance != null and instance != scene_root:
			if not done.has(instance) and not scene_root.is_editable_instance(instance):
				done[instance] = true
				_undo_redo.add_do_method(scene_root, "set_editable_instance", instance, true)
				_undo_redo.add_undo_method(scene_root, "set_editable_instance", instance, false)
			instance = instance.owner
