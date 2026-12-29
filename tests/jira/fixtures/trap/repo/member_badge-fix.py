def remember_level(session, member):
    session.badge_level = member.level_code
    session.badge_label = member.level_code.title() + " member"
