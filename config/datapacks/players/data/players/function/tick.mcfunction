# Scores can be set while a player is offline; /gamemode cannot. The tag makes this happen only once per player.
execute as @a[tag=!approved,scores={approved=1}] run function players:approve
