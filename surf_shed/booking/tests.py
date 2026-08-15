import pytest
from django.contrib.auth import get_user_model
from django.urls import reverse

from surf_shed.booking.models import BookingItem
from surf_shed.booking.models import BookingRecord

BOOKING_PASSWORD = "correct-horse-battery-staple"  # noqa: S105


def make_board(state: BookingItem.State, name: str = "Fish 30L") -> BookingItem:
    return BookingItem.objects.create(
        item_name=name,
        item_state=state,
        item_size_liter=30,
    )


@pytest.fixture
def booking_user(db):
    """The single account do_booking authenticates against."""
    return get_user_model().objects.create_user(
        username="linsurf",
        password=BOOKING_PASSWORD,
    )


@pytest.mark.django_db
def test_visible_excludes_retired_boards():
    bookable = make_board(BookingItem.State.BOOKABLE, "Bookable")
    broken = make_board(BookingItem.State.BROKEN, "Broken")
    need_repair = make_board(BookingItem.State.NEED_REPAIR, "Need repair")
    retired = make_board(BookingItem.State.IS_NO_MORE, "Retired")

    visible = BookingItem.objects.visible()

    assert set(visible) == {bookable, broken, need_repair}
    assert retired not in visible


@pytest.mark.django_db
def test_bookable_returns_only_bookable_boards():
    bookable = make_board(BookingItem.State.BOOKABLE, "Bookable")
    make_board(BookingItem.State.BROKEN, "Broken")
    make_board(BookingItem.State.IS_NO_MORE, "Retired")

    assert list(BookingItem.objects.bookable()) == [bookable]


@pytest.mark.parametrize(
    ("state", "expected"),
    [
        (BookingItem.State.BOOKABLE, True),
        (BookingItem.State.BROKEN, False),
        (BookingItem.State.NEED_REPAIR, False),
        (BookingItem.State.IS_NO_MORE, False),
    ],
)
def test_is_bookable(state, expected):
    assert BookingItem(item_state=state).is_bookable is expected


@pytest.mark.parametrize(
    ("state", "expected"),
    [
        (BookingItem.State.BOOKABLE, None),
        (BookingItem.State.BROKEN, "Trasig"),
        (BookingItem.State.NEED_REPAIR, "Under reparation"),
        (BookingItem.State.IS_NO_MORE, None),
    ],
)
def test_state_badge(state, expected):
    assert BookingItem(item_state=state).state_badge == expected


@pytest.mark.django_db
def test_new_booking_context_omits_retired_boards(client):
    broken = make_board(BookingItem.State.BROKEN, "Broken")
    retired = make_board(BookingItem.State.IS_NO_MORE, "Retired")

    response = client.get(reverse("booking:new_booking"))

    assert response.status_code == 200  # noqa: PLR2004
    boards = list(response.context["boards"])
    assert broken in boards
    assert retired not in boards


@pytest.mark.django_db
def test_board_list_disables_broken_board_only(client):
    make_board(BookingItem.State.BOOKABLE, "Bookable board")
    make_board(BookingItem.State.BROKEN, "Broken board")

    content = client.get(reverse("booking:new_booking")).content.decode()

    bookable_button, broken_button = (
        block for block in content.split("<button")[1:] if "board" in block
    )

    assert "hx-post" in bookable_button
    assert "disabled" not in bookable_button

    assert "disabled" in broken_button
    assert "Trasig" in broken_button
    assert "hx-post" not in broken_button
    assert 'name="board_id"' not in broken_button


@pytest.mark.django_db
def test_do_booking_rejects_broken_board(client, booking_user):
    broken = make_board(BookingItem.State.BROKEN, "Broken")

    response = client.post(
        reverse("booking:do-booking"),
        {
            "auth_password": BOOKING_PASSWORD,
            "board_id": broken.pk,
            "time_data": 10,
            "time_data_end": 11,
            "date_data": "2026-08-15",
        },
        headers={"hx-request": "true"},
    )

    assert response.status_code == 200  # noqa: PLR2004
    assert "Brädan är inte bokningsbar." in response.content.decode()
    assert not BookingRecord.objects.exists()


@pytest.mark.django_db
def test_update_time_and_date_select_rejects_broken_board(client):
    broken = make_board(BookingItem.State.BROKEN, "Broken")

    response = client.post(
        reverse("booking:update-time-and-date-select-view"),
        {"board_id": broken.pk, "board_name": broken.item_name},
        headers={"hx-request": "true"},
    )

    assert response.status_code == 400  # noqa: PLR2004
