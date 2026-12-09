@tool
extends EditorInspectorPlugin
## Adds the Mesh Editor panel to the top of the Inspector for any 3D node that has meshes in it
## (a MeshInstance3D, or e.g. an imported FBX model placed in the scene).

const MeshEditorPanel := preload("mesh_editor_panel.gd")

var undo_redo: EditorUndoRedoManager
## The Mesh Editor EditorPlugin (handles picking materials in the 3D view).
var editor_plugin: EditorPlugin


func _can_handle(object: Object) -> bool:
	var node := object as Node3D
	if node == null or not node.is_inside_tree():
		return false
	var scene_root := EditorInterface.get_edited_scene_root()
	if scene_root == null or (node != scene_root and not scene_root.is_ancestor_of(node)):
		return false
	return node is MeshInstance3D or not node.find_children("*", "MeshInstance3D", true, false).is_empty()


func _parse_begin(object: Object) -> void:
	var panel := MeshEditorPanel.new()
	panel.setup(object as Node3D, undo_redo, editor_plugin)
	add_custom_control(panel)
