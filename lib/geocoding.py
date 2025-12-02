"""Geocoding and location processing."""

import time
from geopy.exc import GeocoderTimedOut, GeocoderServiceError


def get_location_from_coordinates(lat, lon, geolocator, max_retries=3):
    """Reverse geocode coordinates to location name with retry logic."""
    for attempt in range(max_retries):
        try:
            location = geolocator.reverse(f"{lat}, {lon}", language='en', timeout=10)
            if location:
                address = location.raw.get('address', {})
                
                # Try to get a meaningful location name (city level)
                location_name = (
                    address.get('city') or
                    address.get('town') or
                    address.get('village') or
                    address.get('municipality') or
                    address.get('county') or
                    address.get('state_district') or
                    address.get('state')
                )
                
                if location_name:
                    return location_name
                
                # Fallback to display name
                return location.address.split(',')[0].strip()
            
            return None
            
        except GeocoderTimedOut:
            if attempt < max_retries - 1:
                time.sleep(1 * (attempt + 1))  # Exponential backoff
                continue
            return None
        except GeocoderServiceError:
            return None
        except Exception:
            return None
    
    return None


def normalize_location(location):
    """Normalize location names to merge similar locations."""
    if not location:
        return None
    
    # Remove extra spaces and standardize
    location = ' '.join(location.split())
    
    return location


def is_major_city(address_data):
    """Check if location is a major city based on address components."""
    if not address_data:
        return False
    
    # List of major Indian cities (expandable)
    major_cities = {
        'mumbai', 'delhi', 'bangalore', 'bengaluru', 'hyderabad', 
        'chennai', 'kolkata', 'pune', 'ahmedabad', 'surat',
        'jaipur', 'lucknow', 'kanpur', 'nagpur', 'indore',
        'thane', 'bhopal', 'visakhapatnam', 'pimpri-chinchwad', 'patna',
        'vadodara', 'ghaziabad', 'ludhiana', 'agra', 'nashik',
        'kochi', 'cochin', 'thiruvananthapuram', 'trivandrum'
    }
    
    address = address_data.get('address', {})
    city = (address.get('city') or 
           address.get('town') or 
           address.get('village') or 
           address.get('municipality') or
           address.get('state_district', '')).lower()
    
    # Check if it's in major cities list
    if any(major in city for major in major_cities):
        return True
    
    # Check population rank (if available)
    if address.get('type') == 'city' and address.get('importance', 0) > 0.6:
        return True
    
    return False
