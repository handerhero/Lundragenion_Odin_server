package physics

import ct "../contracts"

GRAVITY           :: 15.0
TERMINAL_VELOCITY :: 60.0
AIR_RESIST        :: GRAVITY / (TERMINAL_VELOCITY * TERMINAL_VELOCITY)
GROUND_FRICTION   :: 12.0
AIR_CONTROL       :: 0.3
JUMP_SPEED        :: 7.5
AIR_HORIZ_DRAG    :: 1.8
WALK_SPEED        :: 4.3
RUN_SPEED         :: 7.2
EYE_HEIGHT        :: 1.62

EPS         :: 1e-9
SKIN        :: 1
MAX_SUBSTEP :: 0.5

FLAG_ON_GROUND :: 1 << 0
FLAG_IS_STATIC :: 1 << 1
FLAG_IN_SOLID  :: 1 << 2


