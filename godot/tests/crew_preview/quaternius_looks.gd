class_name QuaterniusLooks
extends RefCounted
## T2 trial: four 18th-century deckhand looks built only from the free Standard parts (Peasant and Ranger sets, rigged hair/beard).
## Each look takes a palette, hair and beard cue from one current crew member, without trying to copy it:
## fuego = crimson coat colour + white hair and white beard; diagnostica = cream and ochre + big white hair; salchipapa = rust/orange + ginger hair;
## omar = lavender and navy + long pale hair (kept short here: the free pack has no long male hair).

static func all() -> Array[Dictionary]:
	return [
		{"id": "q_fuego", "parts": ["Male_Peasant_Arms", "Male_Peasant_Body", "Male_Peasant_Legs", "Male_Ranger_Feet_Boots"], "hair": ["Hair_SimpleParted", "Hair_Beard", "Eyebrows_Regular"],
			"cloth": Color(0.85, 0.16, 0.14), "part_tint": {"Male_Peasant_Legs": Color(0.32, 0.3, 0.34), "Male_Ranger_Feet_Boots": Color(0.5, 0.4, 0.34)},
			"skin": Color(0.62, 0.45, 0.36), "hair_tint": Color(2.6, 2.6, 2.7), "scale": 1.03},
		{"id": "q_diagnostica", "parts": ["Male_Peasant_Arms", "Male_Peasant_Body", "Male_Peasant_Legs", "Male_Peasant_Feet"], "hair": ["Hair_SimpleParted", "Hair_Beard", "Eyebrows_Regular"],
			"cloth": Color(1.15, 1.08, 0.9), "part_tint": {"Male_Peasant_Legs": Color(0.95, 0.82, 0.6), "Male_Peasant_Feet": Color(0.8, 0.6, 0.42)},
			"skin": Color(0.85, 0.68, 0.55), "hair_tint": Color(2.3, 2.2, 2.1), "scale": 1.08},
		{"id": "q_salchipapa", "parts": ["Male_Ranger_Arms", "Male_Ranger_Body", "Male_Ranger_Legs", "Male_Peasant_Feet"], "hair": ["Hair_SimpleParted", "Eyebrows_Regular"],
			"cloth": Color(1.9, 0.75, 0.35), "part_tint": {"Male_Ranger_Legs": Color(0.35, 0.28, 0.25), "Male_Peasant_Feet": Color(0.45, 0.3, 0.22)},
			"skin": Color(1.0, 0.82, 0.72), "hair_tint": Color(2.4, 0.9, 0.3), "scale": 0.98},
		{"id": "q_omar", "parts": ["Male_Ranger_Arms", "Male_Ranger_Body", "Male_Peasant_Legs", "Male_Ranger_Feet_Boots"], "hair": ["Hair_SimpleParted", "Eyebrows_Regular"],
			"cloth": Color(0.95, 0.75, 1.5), "part_tint": {"Male_Peasant_Legs": Color(0.32, 0.36, 0.6), "Male_Ranger_Feet_Boots": Color(0.4, 0.32, 0.3)},
			"skin": Color(0.78, 0.6, 0.5), "hair_tint": Color(1.7, 1.5, 2.4), "scale": 1.0},
	]
