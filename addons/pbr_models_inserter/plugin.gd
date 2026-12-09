@tool
extends EditorPlugin

const FbxPlacerDock := preload("fbx_placer_dock.gd")

var _dock: Control


func _enter_tree() -> void:
	_dock = FbxPlacerDock.new()
	_dock.name = "FBX Placer"
	_dock.undo_redo = get_undo_redo()
	add_control_to_dock(DOCK_SLOT_RIGHT_UL, _dock)


func _exit_tree() -> void:
	if _dock:
		remove_control_from_docks(_dock)
		_dock.queue_free()
		_dock = null
