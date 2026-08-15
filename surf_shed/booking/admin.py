from django.contrib import admin

from surf_shed.booking.models import BookingItem
from surf_shed.booking.models import BookingRecord

# Register your models here.


@admin.register(BookingItem)
class BookingItemAdmin(admin.ModelAdmin):
    list_display = ["item_name", "item_category", "item_state", "item_size_liter"]
    list_filter = ["item_state", "item_category"]


@admin.register(BookingRecord)
class YourModelAdmin(admin.ModelAdmin):
    readonly_fields = ["booking_reference"]
