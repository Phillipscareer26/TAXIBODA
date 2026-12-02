import React from 'react';
const MapView = React.forwardRef(({ children, onPress }, ref) => (
  <div data-map><button data-maptap onClick={() => onPress && onPress({ nativeEvent: { coordinate: { latitude: 0.3776, longitude: 32.6508 } } })}>[map tap]</button>{children}</div>
));
export default MapView;
export const Marker = ({ title }) => <i data-marker>{title || 'pin'}</i>;
export const Circle = () => <i data-circle />;
export const Polygon = () => <i data-polygon />;
