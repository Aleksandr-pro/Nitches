class_name WRS2SlickMaterial
extends RefCounted

## Frictionless contact material for the vehicle chassis.
##
## The car is a single RigidBody3D box, not four simulated wheels, so engine
## contact friction would act as a second, uncontrollable tyre model.  Godot's
## default friction 1.0 produces ~14.5 kN of resistance on a 1480 kg body -
## more than the drivetrain's ~9 kN - and the car cannot pull away at all.
## Grip belongs to vehicle.gd, so the contact is made frictionless here.

static func build() -> PhysicsMaterial:
	var material := PhysicsMaterial.new()
	material.friction = 0.0
	material.bounce = 0.0
	material.rough = false
	return material
