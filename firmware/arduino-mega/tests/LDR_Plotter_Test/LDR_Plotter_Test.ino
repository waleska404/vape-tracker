// Functional reconstruction of the three-series plot: 0, 1023, sensor.
void setup() {
    Serial.begin(9600);
}
void loop() {
    Serial.print(0);
    Serial.print('\t');
    Serial.print(1023);
    Serial.print('\t');
    Serial.println(analogRead(A0));
    delay(100);
}
