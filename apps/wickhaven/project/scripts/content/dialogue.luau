-- Original dialogue, signs, and item banners for Wickhaven's Last Light.
-- Every page stays under the engine ui.Text 128-byte capacity.
return {
  npcs = {
    maren = {
      name = "Maren",
      pages = {
        "Tavi! The Everflame is gone from the lighthouse. Fog's already creeping over the breakwater.",
        "Tobin saw a great ash-winged thing drag it toward the old Sunken Lantern, up the cliff path.",
        "Take the east path and bring our light home.",
      },
      after_flag = "flag.everflame_recovered",
      after_pages = {
        "The beacon's burning again. Wickhaven owes you its mornings.",
      },
    },
    old_pell = {
      name = "Old Pell",
      requires_flag_off = "flag.shield_granted",
      pages = {
        "That thing's wings are all ash and ember. Take this Lamp-Shield.",
        "Hold Attack to brace. Raise it just before a hit lands to parry - embers fly back!",
        "Tap Attack for a three-hit combo. Hold, then release a charged guard for a spin slash.",
        "Flares crack walls and wake braziers. Mind the floor vents down there.",
      },
      gives_shield = true,
      sets_flag = "flag.shield_granted",
      banner_pages = {
        "Lamp-Shield - Hold Attack to brace; a timed raise parries.",
      },
      repeat_pages = {
        "Hold Attack to parry. Light braziers with flares - some hide caches.",
      },
    },
    june = {
      name = "June",
      pages = {
        "You look half-drowned, love. Sit, have some chowder - on the house.",
      },
      heal = true,
      repeat_pages = {
        "Wickhaven's ovens only stay lit while the Everflame burns. Bring it back, hm?",
      },
    },
    tobin = {
      name = "Tobin",
      pages = {
        "I saw it! Big as a boat sail, with a glowing lantern stuck to its belly!",
        "It flew into the old lighthouse and the doors slammed shut. Some walls inside look ready to fall!",
        "Maren says the cistern key is kept in a lamp room somewhere inside.",
      },
      repeat_pages = {
        "A good bang opens cracked walls! Light the vault braziers and a hidden cache appears.",
      },
    },
  },
  signs = {
    village_notice = {
      pages = { "Wickhaven - home of the Everflame. Please wipe your boots." },
    },
    cliff_trail = {
      pages = { "CLIFF PATH - Wickhaven Lighthouse. Mind the gulls. They bite." },
    },
    pine_hollow = {
      pages = { "PINE HOLLOW - Stay on the path. The trees lean in when they think you're lost." },
    },
    lighthouse_door = {
      pages = { "SUNKEN LANTERN - Keeper's use only. Danger: unstable masonry." },
    },
  },
  banners = {
    shield = "Lamp-Shield - Hold Attack to brace; a timed raise parries.",
    key = "Cistern Key - Opens the hub's north door.",
    flares = "Signal Flares - Toss with Q/ITEM. Crack walls and ash shells.",
    tideheart = "Tideheart - Your resolve grows. Max hearts +1.",
    everflame = "Everflame - Wickhaven's light is yours to carry home.",
    lamp_saved = "Lamp lit. Progress saved.",
    rack = "Flares refilled to 8.",
    hub_locked = "Locked. A cistern key would fit this door.",
    crack_hint = "The north wall is cracked. Toss a Signal Flare at it!",
    crack_open = "The cracked wall bursts open!",
    boss_coat = "Its ash coat turns the blade. A Signal Flare could break it.",
    boss_cocoon = "The ash cocoon holds. A Signal Flare could crack it.",
    boss_phase_two = "The ash coat splits! Crack the cocoon with a flare.",
    parry = "Perfect parry!",
    secret_open = "The hidden cache grinds open!",
    brazier_lit = "The brazier roars to life.",
    no_flares = "No Signal Flares. Refill at the rack in the Flare Vault.",
    game_saved = "Progress saved.",
    game_over = "The fog closes in...",
  },
  ending = {
    pages = {
      "The Everflame roars back to life in the Beacon Chamber.\n\nWarm light sweeps over Wickhaven's roofs and the breakwater.",
      "The fog breaks. June's ovens glow, Maren rings the harbor bell, and Old Pell climbs the stairs to polish the great lens.",
      "WICKHAVEN'S LAST LIGHT\n\nAn original top-down adventure made with Loomis.\n\nThank you for playing!",
    },
  },
}
